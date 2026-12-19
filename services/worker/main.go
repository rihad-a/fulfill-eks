package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/sqs"
	"github.com/aws/aws-sdk-go-v2/service/sqs/types"
)

// Event represents a message from SQS
type Event struct {
	Type      string                 `json:"type"`
	Payload   map[string]interface{} `json:"payload"`
	Timestamp string                 `json:"timestamp"`
}

var sqsClient *sqs.Client

func main() {
	sqsQueue := os.Getenv("SQS_QUEUE_URL")
	if sqsQueue == "" {
		log.Fatal("SQS_QUEUE_URL is required")
	}

	// AWS credentials come from EKS Pod Identity, region from AWS_REGION
	cfg, err := config.LoadDefaultConfig(context.Background())
	if err != nil {
		log.Fatalf("Failed to load AWS config: %v", err)
	}
	sqsClient = sqs.NewFromConfig(cfg)

	// Internal service URLs for event-driven calls
	services := map[string]string{
		"inventory":    getEnv("INVENTORY_SERVICE_URL", "http://inventory-service:8082"),
		"payment":      getEnv("PAYMENT_SERVICE_URL", "http://payment-service:8083"),
		"notification": getEnv("NOTIFICATION_SERVICE_URL", "http://notification-service:8084"),
		"shipping":     getEnv("SHIPPING_SERVICE_URL", "http://shipping-service:8085"),
		"order":        getEnv("ORDER_SERVICE_URL", "http://order-service:8081"),
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Health check endpoint
	go func() {
		mux := http.NewServeMux()
		mux.HandleFunc("/livez", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) })
		mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			json.NewEncoder(w).Encode(map[string]string{"status": "ok", "service": "worker"})
		})
		port := getEnv("HEALTH_PORT", "8090")
		log.Printf("Worker health check on :%s", port)
		http.ListenAndServe(":"+port, mux)
	}()

	// Graceful shutdown
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigChan
		log.Println("Shutting down worker...")
		cancel()
	}()

	log.Println("Worker started, polling SQS for events...")
	pollAndProcess(ctx, sqsQueue, services)
}

func pollAndProcess(ctx context.Context, queueURL string, services map[string]string) {
	client := &http.Client{Timeout: 10 * time.Second}

	for {
		select {
		case <-ctx.Done():
			log.Println("Worker stopped")
			return
		default:
			messages := receiveSQSMessages(ctx, queueURL)

			for _, msg := range messages {
				var event Event
				if err := json.Unmarshal([]byte(aws.ToString(msg.Body)), &event); err != nil {
					// Unparseable messages will never succeed, delete them
					log.Printf("Failed to parse event, deleting: %v", err)
					deleteSQSMessage(queueURL, msg)
					continue
				}

				log.Printf("Processing event: %s", event.Type)

				if err := handleEvent(client, services, event); err != nil {
					// Not deleted: SQS redelivers after the visibility timeout,
					// then moves it to the DLQ after maxReceiveCount attempts
					log.Printf("Failed to handle event %s, will retry: %v", event.Type, err)
					continue
				}

				log.Printf("Successfully processed: %s", event.Type)
				deleteSQSMessage(queueURL, msg)
			}
		}
	}
}

func handleEvent(client *http.Client, services map[string]string, event Event) error {
	p := event.Payload
	orderID := intVal(p["order_id"])

	switch event.Type {

	case "order.created":
		customerID, _ := p["customer_id"].(string)

		// 1. Reserve inventory
		log.Printf("  -> Reserving inventory for order %d", orderID)
		code, err := call(client, http.MethodPost, services["inventory"]+"/reserve", map[string]interface{}{
			"order_id": orderID,
			"items":    p["items"],
		}, nil)
		if err != nil {
			return err
		}
		if code >= 400 {
			// Out of stock or unknown product: cancel the order
			log.Printf("  -> Reservation rejected (%d), cancelling order %d", code, orderID)
			return updateOrderStatus(client, services, orderID, "cancelled")
		}

		// 2. Process payment (payment-service publishes payment.completed or payment.failed)
		log.Printf("  -> Processing payment for order %d", orderID)
		code, err = call(client, http.MethodPost, services["payment"]+"/charge", map[string]interface{}{
			"order_id":    orderID,
			"customer_id": customerID,
			"amount":      p["total"],
			"currency":    p["currency"],
			"method":      "card",
		}, nil)
		if err != nil {
			// Release the reservation so the retry does not reserve twice
			call(client, http.MethodPost, services["inventory"]+"/release", map[string]interface{}{"order_id": orderID}, nil)
			return err
		}
		if code >= 400 && code != http.StatusPaymentRequired {
			log.Printf("  -> Charge rejected (%d) for order %d", code, orderID)
		}

	case "payment.completed":
		log.Printf("  -> Payment successful, confirming order %d", orderID)
		code, err := call(client, http.MethodPut, services["order"]+"/status", map[string]interface{}{
			"order_id":   orderID,
			"new_status": "confirmed",
		}, nil)
		if err != nil || code >= 400 {
			// Order was cancelled meanwhile: no confirmation
			return err
		}
		customerID, _ := p["customer_id"].(string)
		return notify(client, services, customerID, "order_confirmed", map[string]interface{}{
			"OrderID":      orderID,
			"CustomerName": customerID,
			"Total":        p["amount"],
			"Currency":     p["currency"],
		})

	case "payment.failed":
		log.Printf("  -> Payment failed, cancelling order %d", orderID)
		if _, err := call(client, http.MethodPost, services["inventory"]+"/release", map[string]interface{}{"order_id": orderID}, nil); err != nil {
			return err
		}
		if err := updateOrderStatus(client, services, orderID, "cancelled"); err != nil {
			return err
		}
		customerID, _ := p["customer_id"].(string)
		return notify(client, services, customerID, "payment_failed", map[string]interface{}{"OrderID": orderID})

	case "order.status_changed":
		newStatus, _ := p["new_status"].(string)

		switch newStatus {
		case "processing":
			customerID, err := orderCustomer(client, services, orderID)
			if err != nil {
				return err
			}
			log.Printf("  -> Creating shipment for order %d", orderID)
			_, err = call(client, http.MethodPost, services["shipping"]+"/shipments", map[string]interface{}{
				"order_id":       orderID,
				"recipient_name": customerID,
			}, nil)
			return err

		case "shipped":
			if err := syncShipment(client, services, orderID, "in_transit"); err != nil {
				return err
			}
			customerID, err := orderCustomer(client, services, orderID)
			if err != nil {
				return err
			}
			log.Printf("  -> Sending shipping notification for order %d", orderID)
			return notify(client, services, customerID, "order_shipped", map[string]interface{}{"OrderID": orderID})

		case "delivered":
			if err := syncShipment(client, services, orderID, "delivered"); err != nil {
				return err
			}
			customerID, err := orderCustomer(client, services, orderID)
			if err != nil {
				return err
			}
			log.Printf("  -> Sending delivery notification for order %d", orderID)
			return notify(client, services, customerID, "order_delivered", map[string]interface{}{"OrderID": orderID})

		case "cancelled":
			if err := syncShipment(client, services, orderID, "cancelled"); err != nil {
				return err
			}
			log.Printf("  -> Releasing inventory reservation for order %d", orderID)
			if _, err := call(client, http.MethodPost, services["inventory"]+"/release", map[string]interface{}{"order_id": orderID}, nil); err != nil {
				return err
			}
			// 404 or 409 means there is no completed payment to refund
			log.Printf("  -> Processing refund for order %d", orderID)
			_, err := call(client, http.MethodPost, services["payment"]+"/refund", map[string]interface{}{
				"order_id": orderID,
				"reason":   "order cancelled",
			}, nil)
			return err
		}

	case "shipment.in_transit":
		log.Printf("  -> Shipment in transit, updating order %d to shipped", orderID)
		return updateOrderStatus(client, services, orderID, "shipped")

	case "shipment.delivered":
		log.Printf("  -> Shipment delivered, updating order %d to delivered", orderID)
		return updateOrderStatus(client, services, orderID, "delivered")

	case "shipment.created", "payment.refunded":
		log.Printf("  -> %s for order %d (no action)", event.Type, orderID)

	default:
		log.Printf("  -> Unknown event type: %s (skipping)", event.Type)
	}

	return nil
}

// call sends a JSON request. It returns an error only for network failures and
// 5xx responses (retryable). 4xx responses are returned as a status code and logged.
func call(client *http.Client, method, url string, body interface{}, out interface{}) (int, error) {
	var reader io.Reader
	if body != nil {
		data, err := json.Marshal(body)
		if err != nil {
			return 0, err
		}
		reader = bytes.NewReader(data)
	}

	req, err := http.NewRequest(method, url, reader)
	if err != nil {
		return 0, err
	}
	req.Header.Set("Content-Type", "application/json")

	resp, err := client.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	respBody, _ := io.ReadAll(resp.Body)

	if resp.StatusCode >= 500 {
		return resp.StatusCode, fmt.Errorf("%s %s returned %d: %s", method, url, resp.StatusCode, respBody)
	}
	if resp.StatusCode >= 400 {
		log.Printf("  -> %s %s returned %d: %s", method, url, resp.StatusCode, bytes.TrimSpace(respBody))
		return resp.StatusCode, nil
	}
	if out != nil {
		if err := json.Unmarshal(respBody, out); err != nil {
			return resp.StatusCode, err
		}
	}
	return resp.StatusCode, nil
}

// updateOrderStatus moves an order to a new status. An invalid transition (409)
// means the order is already past this step, so it is not retried.
func updateOrderStatus(client *http.Client, services map[string]string, orderID int, status string) error {
	_, err := call(client, http.MethodPut, services["order"]+"/status", map[string]interface{}{
		"order_id":   orderID,
		"new_status": status,
	}, nil)
	return err
}

// syncShipment keeps the shipment status in step with an order status set from the
// dashboard. A 404 means the order has no shipment yet, which is fine.
func syncShipment(client *http.Client, services map[string]string, orderID int, status string) error {
	log.Printf("  -> Updating shipment for order %d to %s", orderID, status)
	_, err := call(client, http.MethodPut, services["shipping"]+"/shipments/status", map[string]interface{}{
		"order_id": orderID,
		"status":   status,
	}, nil)
	return err
}

func orderCustomer(client *http.Client, services map[string]string, orderID int) (string, error) {
	var order struct {
		CustomerID string `json:"customer_id"`
	}
	code, err := call(client, http.MethodGet, fmt.Sprintf("%s/%d", services["order"], orderID), nil, &order)
	if err != nil {
		return "", err
	}
	if code >= 400 || order.CustomerID == "" {
		return "", errors.New("order customer not found")
	}
	return order.CustomerID, nil
}

func notify(client *http.Client, services map[string]string, recipient, template string, data map[string]interface{}) error {
	if recipient == "" {
		log.Printf("  -> No recipient for %s, skipping notification", template)
		return nil
	}
	_, err := call(client, http.MethodPost, services["notification"]+"/send", map[string]interface{}{
		"recipient": recipient,
		"channel":   "email",
		"template":  template,
		"data":      data,
	}, nil)
	return err
}

func intVal(v interface{}) int {
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	}
	return 0
}

func receiveSQSMessages(ctx context.Context, queueURL string) []types.Message {
	// Long polling: waits up to 20s for messages, returns early on shutdown
	out, err := sqsClient.ReceiveMessage(ctx, &sqs.ReceiveMessageInput{
		QueueUrl:            aws.String(queueURL),
		MaxNumberOfMessages: 10,
		WaitTimeSeconds:     20,
	})
	if err != nil {
		if ctx.Err() == nil {
			log.Printf("Failed to receive messages: %v", err)
			time.Sleep(5 * time.Second)
		}
		return nil
	}
	return out.Messages
}

func deleteSQSMessage(queueURL string, msg types.Message) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if _, err := sqsClient.DeleteMessage(ctx, &sqs.DeleteMessageInput{
		QueueUrl:      aws.String(queueURL),
		ReceiptHandle: msg.ReceiptHandle,
	}); err != nil {
		log.Printf("Failed to delete message: %v", err)
	}
}

func getEnv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
