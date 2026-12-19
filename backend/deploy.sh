#!/usr/bin/env bash
# Deploy Buddy's cloud function to AWS Lambda (us-east-1) behind a function URL.
# Re-running updates the code. Needs: aws CLI signed in, uv.
# The shared key that the phone sends in x-buddy-key lives in backend/.buddy_key (git-ignored).
set -euo pipefail
cd "$(dirname "$0")"

REGION=us-east-1
# Venue Wi-Fi drops connections; let the CLI retry uploads.
export AWS_RETRY_MODE=standard AWS_MAX_ATTEMPTS=6
FN=lens-assist-buddy
ROLE=lens-assist-buddy-lambda
TAGS="Owner=lenskart-hackathon-user14,Project=lens-assist"

[ -f .buddy_key ] || { umask 077; openssl rand -hex 24 > .buddy_key; }
KEY=$(cat .buddy_key)

echo "== package"
rm -rf build && mkdir -p build/pkg
uv pip install -q --target build/pkg --python-platform aarch64-manylinux2014 --python-version 3.13 \
  --only-binary :all: anthropic
cp app.py food.py build/pkg/
cp ../indian_dishes_nutrition_per100g.csv build/pkg/  # shared INDB table (not committed)
# boto3 and botocore come with the Lambda Python runtime; leaving them out keeps the upload small.
rm -rf build/pkg/boto3* build/pkg/botocore* build/pkg/s3transfer* build/pkg/jmespath*
(cd build/pkg && zip -q -r ../function.zip . -x '*.pyc' -x '__pycache__/*')
ls -lh build/function.zip

echo "== IAM role"
if ! aws iam get-role --role-name $ROLE >/dev/null 2>&1; then
  aws iam create-role --role-name $ROLE --tags Key=Owner,Value=lenskart-hackathon-user14 \
    --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name $ROLE --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  aws iam put-role-policy --role-name $ROLE --policy-name bedrock-invoke --policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["bedrock:InvokeModel","bedrock:InvokeModelWithResponseStream","bedrock:Converse"],"Resource":"*"}]}'
  echo "waiting for the new role to propagate"; sleep 12
fi
ROLE_ARN=$(aws iam get-role --role-name $ROLE --query Role.Arn --output text)

ENV="Variables={BUDDY_KEY=$KEY,USD_INR=92.47}"
echo "== function"
if aws lambda get-function --region $REGION --function-name $FN >/dev/null 2>&1; then
  aws lambda update-function-code --region $REGION --function-name $FN --zip-file fileb://build/function.zip >/dev/null
  aws lambda wait function-updated --region $REGION --function-name $FN
  aws lambda update-function-configuration --region $REGION --function-name $FN --environment "$ENV" >/dev/null
else
  aws lambda create-function --region $REGION --function-name $FN --runtime python3.13 --architectures arm64 \
    --handler app.handler --role "$ROLE_ARN" --zip-file fileb://build/function.zip \
    --timeout 30 --memory-size 512 --environment "$ENV" --tags "$TAGS" >/dev/null
  aws lambda wait function-active --region $REGION --function-name $FN
  aws lambda create-function-url-config --region $REGION --function-name $FN --auth-type NONE >/dev/null
  # Public URL; every request must still carry the shared key (checked in app.py).
  aws lambda add-permission --region $REGION --function-name $FN --statement-id public-url \
    --action lambda:InvokeFunctionUrl --principal '*' --function-url-auth-type NONE >/dev/null
  aws lambda add-permission --region $REGION --function-name $FN --statement-id public-invoke \
    --action lambda:InvokeFunction --principal '*' >/dev/null 2>&1 || true
fi
aws lambda wait function-updated --region $REGION --function-name $FN
URL=$(aws lambda get-function-url-config --region $REGION --function-name $FN --query FunctionUrl --output text)
echo "$URL" > .buddy_url
echo "== deployed: $URL"
