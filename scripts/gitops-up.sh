#!/usr/bin/env bash
set -euo pipefail

ENV=$1

cd "$(dirname "$0")/../kubernetes"

aws eks update-kubeconfig --region eu-west-2 --name "$ENV-fulfill-eks-cluster"

helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

helm upgrade --install argocd argo/argo-cd --version 10.20.12 \
  -n argocd --create-namespace \
  -f helm/argocd/values.yaml \
  -f "helm/argocd/values-$ENV.yaml" \
  --wait

kubectl apply -f "argocd/root-$ENV.yaml"
