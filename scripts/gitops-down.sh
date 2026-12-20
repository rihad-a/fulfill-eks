#!/usr/bin/env bash
set -euo pipefail

ENV=$1

aws eks update-kubeconfig --region eu-west-2 --name "$ENV-fulfill-eks-cluster"

kubectl patch application "root-$ENV" -n argocd --type merge -p '{"spec":{"syncPolicy":null}}'
kubectl delete ingress argocd-server -n argocd --ignore-not-found
kubectl delete application kube-prometheus-stack "overlay-$ENV" karpenter-node-pool -n argocd --ignore-not-found
kubectl delete pvc --all -n postgres
kubectl delete pvc --all -n redis
kubectl delete pvc --all -n monitoring
sleep 120
kubectl delete application "root-$ENV" -n argocd --ignore-not-found
helm uninstall argocd -n argocd
