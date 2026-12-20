#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=dbt-pet03
REGION=europe-west4

echo "setting up the cluster ... "
gcloud container clusters create-auto gemma-cluster \
  --project "$PROJECT_ID" \
  --region "$REGION" \
  --release-channel rapid


gcloud container clusters get-credentials gemma-cluster \
  --project "$PROJECT_ID" \
  --region "$REGION"


echo "applying the deployment manifest ..."
kubectl apply -f gemma-deployment.yaml

echo "monitoring the pods ... "
kubectl get pods --watch
