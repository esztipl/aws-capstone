#!/bin/zsh
# Usage: ./athena_query.sh "SQL query"
# Runs a query in Athena (primary workgroup, results in s3://query-results-38607/),
# waits for it to finish and prints the result as a table.
REGION=us-east-1
SQL="$1"

QID=$(aws athena start-query-execution --region $REGION --work-group primary \
  --query-string "$SQL" \
  --result-configuration OutputLocation=s3://query-results-38607/ \
  --query QueryExecutionId --output text) || exit 1
echo "QueryExecutionId: $QID"

while true; do
  STATE=$(aws athena get-query-execution --region $REGION --query-execution-id $QID \
    --query 'QueryExecution.Status.State' --output text)
  [[ "$STATE" == "SUCCEEDED" || "$STATE" == "FAILED" || "$STATE" == "CANCELLED" ]] && break
  sleep 2
done
echo "State: $STATE"
if [[ "$STATE" != "SUCCEEDED" ]]; then
  aws athena get-query-execution --region $REGION --query-execution-id $QID \
    --query 'QueryExecution.Status.StateChangeReason' --output text
  exit 1
fi

aws athena get-query-execution --region $REGION --query-execution-id $QID \
  --query 'QueryExecution.Statistics.DataScannedInBytes' --output text | xargs -I{} echo "Data scanned: {} bytes"
# Print rows as a pipe-separated table (empty cells shown as NULL)
aws athena get-query-results --region $REGION --query-execution-id $QID --output json \
  | python3 -c '
import json,sys
rows=json.load(sys.stdin)["ResultSet"]["Rows"]
for r in rows:
    print(" | ".join(d.get("VarCharValue","NULL") for d in r["Data"]))
'
