#!/usr/bin/env bash
set - euo pipefail

PROJECT_ID=dbt-pet03
REGION=europe-west1

gcloud container clusters delete gemma-cluster \
    --project "$PROJECT_ID" --region $REGION --quiet
