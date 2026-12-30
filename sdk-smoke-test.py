#!/usr/bin/env python3
"""Smoke-test real Python SDK calls against the active GCP/AWS emulators.

Defaults follow provider selection in env.sh: Floci GCP + Floci (primary)
or LocalCloud + LocalStack (fallback). AWS uses boto3; GCP uses google-cloud-*.

Usage:
    source ~/projects/cloud_computing/cloud-lab-app/env.sh
    python3 -m venv .venv-sdk && source .venv-sdk/bin/activate
    pip install -r requirements-sdk.txt
    python sdk-smoke-test.py

Every test runs a real client operation and removes the resource it created.
Tests that need explicit client configuration are marked in the output so it is
clear which services are true drop-ins after `source env.sh` and which need a
small client_options change.
"""

import argparse
import io
import json
import os
import signal
import sys
import time
import uuid
import zipfile

PREFIX = "sdk-" + uuid.uuid4().hex[:8]
GCP_PROVIDER = os.environ.get("CLOUDLAB_GCP_PROVIDER") or (
    "floci-gcp" if os.environ.get("GOOGLE_CLOUD_PROJECT") == "floci-local" else "localcloud"
)
AWS_PROVIDER = os.environ.get("CLOUDLAB_AWS_PROVIDER") or "floci"
GATEWAY = (
    os.environ.get("LOCALCLOUD_GATEWAY")
    or os.environ.get("BIGQUERY_EMULATOR_HOST")
    or ("http://127.0.0.1:4588" if GCP_PROVIDER == "floci-gcp" else "http://127.0.0.1:5380")
).rstrip("/")


class TestTimeout(TimeoutError):
    pass


def _alarm(_signum, _frame):
    raise TestTimeout("test timed out")


signal.signal(signal.SIGALRM, _alarm)


def wait_for(op, timeout=60):
    if op is None:
        return None
    if hasattr(op, "result"):
        return op.result(timeout=timeout)
    return op


def run_test(name, fn, limit=60):
    started = time.monotonic()
    signal.alarm(int(limit))
    try:
        detail = fn()
        elapsed = time.monotonic() - started
        print(f"PASS  {name} ({elapsed:.1f}s): {detail}", flush=True)
        return True
    except Exception as exc:
        elapsed = time.monotonic() - started
        message = str(exc).strip().replace("\n", " ")[:240]
        print(f"FAIL  {name} ({elapsed:.1f}s): {type(exc).__name__}: {message}", flush=True)
        return False
    finally:
        signal.alarm(0)


# --------------------------------------------------------------------------
# GCP - LocalCloud
# --------------------------------------------------------------------------

def gcp_storage():
    from google.cloud import storage

    project = os.environ["GOOGLE_CLOUD_PROJECT"]
    client = storage.Client(project=project)
    bucket = client.bucket(f"{PREFIX}-gcs")
    blob = None
    try:
        bucket.create(location="US")
        blob = bucket.blob("hello.txt")
        blob.upload_from_string("hello from python sdk")
        data = blob.download_as_text()
        blobs = [b.name for b in client.list_blobs(bucket.name)]
        assert data == "hello from python sdk", data
        assert "hello.txt" in blobs, blobs
        return "plain Client(project=...) - bucket/upload/download/list OK"
    finally:
        try:
            if blob is not None:
                blob.delete()
            bucket.delete()
        except Exception:
            pass


def gcp_bigquery():
    from google.auth.credentials import AnonymousCredentials
    from google.cloud import bigquery

    client = bigquery.Client(
        project=os.environ["GOOGLE_CLOUD_PROJECT"],
        credentials=AnonymousCredentials(),
        client_options={"api_endpoint": os.environ["BIGQUERY_EMULATOR_HOST"]},
    )
    try:
        rows = list(client.query("SELECT 1 AS v, 'ok' AS s").result(timeout=15))
        assert rows and rows[0]["v"] == 1 and rows[0]["s"] == "ok", rows
        return "configured (AnonymousCredentials + BIGQUERY_EMULATOR_HOST) - query OK"
    finally:
        client.close()


def gcp_pubsub():
    from google.cloud import pubsub_v1

    project = os.environ["GOOGLE_CLOUD_PROJECT"]
    publisher = pubsub_v1.PublisherClient()
    subscriber = pubsub_v1.SubscriberClient()
    topic = publisher.topic_path(project, f"{PREFIX}-topic")
    subscription = subscriber.subscription_path(project, f"{PREFIX}-sub")
    topic_created = False
    sub_created = False
    try:
        publisher.create_topic(request={"name": topic})
        topic_created = True
        subscriber.create_subscription(request={"name": subscription, "topic": topic})
        sub_created = True
        message_id = publisher.publish(topic, b"hello pubsub").result(timeout=10)
        response = subscriber.pull(request={"subscription": subscription, "max_messages": 5}, timeout=10)
        messages = response.received_messages
        assert messages and messages[0].message.data == b"hello pubsub", messages
        subscriber.acknowledge(request={"subscription": subscription, "ack_ids": [m.ack_id for m in messages]})
        return f"plain clients - publish/pull/ack OK (id={message_id[:10]}...)"
    finally:
        try:
            if sub_created:
                subscriber.delete_subscription(request={"subscription": subscription})
            if topic_created:
                publisher.delete_topic(request={"topic": topic})
        except Exception:
            pass


def gcp_firestore():
    from google.cloud import firestore
    from google.cloud.firestore_v1.base_query import FieldFilter

    client = firestore.Client(project=os.environ["GOOGLE_CLOUD_PROJECT"])
    collection = client.collection(f"{PREFIX}-items")
    ref = collection.document("doc1")
    try:
        ref.set({"name": "hello", "count": 1})
        data = ref.get().to_dict()
        found = [doc.id for doc in collection.where(filter=FieldFilter("name", "==", "hello")).stream()]
        assert data == {"name": "hello", "count": 1}, data
        assert found == ["doc1"], found
        return "plain Client(project=...) - set/get/query OK"
    finally:
        try:
            ref.delete()
        except Exception:
            pass


def gcp_spanner():
    from google.cloud import spanner

    project = os.environ["GOOGLE_CLOUD_PROJECT"]
    client = spanner.Client(project=project)
    instance_id = f"{PREFIX}-spanner"
    instance = client.instance(
        instance_id,
        configuration_name=f"projects/{project}/instanceConfigs/emulator-config",
        display_name="SDK smoke test",
        node_count=1,
    )
    created = False
    try:
        instance.create().result(timeout=45)
        created = True
        database = instance.database(
            f"{PREFIX}-db",
            ddl_statements=["CREATE TABLE Messages (Id INT64 NOT NULL, Message STRING(100)) PRIMARY KEY (Id)"],
        )
        database.create().result(timeout=45)
        with database.batch() as batch:
            batch.insert("Messages", columns=("Id", "Message"), values=[(1, "hello spanner")])
        with database.snapshot() as snapshot:
            rows = list(snapshot.execute_sql("SELECT Message FROM Messages WHERE Id = 1"))
        assert rows == [["hello spanner"]], rows
        return "plain Client(project=...) - instance/db/DDL/insert/query OK"
    finally:
        if created:
            try:
                wait_for(instance.delete(), timeout=30)
            except Exception:
                pass


def gcp_bigtable():
    from google.cloud import bigtable

    client = bigtable.Client(project=os.environ["GOOGLE_CLOUD_PROJECT"], admin=True)
    instance = client.instance(f"{PREFIX}-bt")
    created = False
    try:
        wait_for(
            instance.create(clusters=[instance.cluster("local-cluster", location_id="us-central1-a", serve_nodes=1)]),
            timeout=45,
        )
        created = True
        table = instance.table("messages")
        table.create(column_families={"cf": None})
        row = table.direct_row(b"row-1")
        row.set_cell("cf", b"message", b"hello bigtable")
        row.commit()
        value = table.read_row(b"row-1").cells["cf"][b"message"][0].value
        assert value == b"hello bigtable", value
        return "plain Client(project=...) - instance/table/write/read OK"
    finally:
        if created:
            try:
                wait_for(instance.delete(), timeout=30)
            except Exception:
                pass


def gcp_secretmanager():
    from google.auth.credentials import AnonymousCredentials
    from google.cloud import secretmanager

    client = secretmanager.SecretManagerServiceClient(
        credentials=AnonymousCredentials(),
        transport="rest",
        client_options={"api_endpoint": GATEWAY},
    )
    parent = f"projects/{os.environ['GOOGLE_CLOUD_PROJECT']}"
    secret = client.create_secret(
        request={
            "parent": parent,
            "secret_id": f"{PREFIX}-secret",
            "secret": {"replication": {"automatic": {}}},
        }
    )
    try:
        version = client.add_secret_version(request={"parent": secret.name, "payload": {"data": b"hello secret manager"}})
        data = client.access_secret_version(request={"name": version.name}).payload.data
        assert data == b"hello secret manager", data
        return "configured (REST transport + AnonymousCredentials + gateway) - create/version/access OK"
    finally:
        try:
            client.delete_secret(request={"name": secret.name})
        except Exception:
            pass


def gcp_kms():
    from google.auth.credentials import AnonymousCredentials
    from google.cloud import kms

    client = kms.KeyManagementServiceClient(
        credentials=AnonymousCredentials(),
        transport="rest",
        client_options={"api_endpoint": GATEWAY},
    )
    parent = f"projects/{os.environ['GOOGLE_CLOUD_PROJECT']}/locations/global"
    rings = list(client.list_key_rings(request={"parent": parent}))
    return f"configured (REST transport + AnonymousCredentials + gateway) - list_key_rings OK ({len(rings)} rings)"


def gcp_tasks():
    from google.auth.credentials import AnonymousCredentials
    from google.cloud import tasks_v2

    client = tasks_v2.CloudTasksClient(
        credentials=AnonymousCredentials(),
        transport="rest",
        client_options={"api_endpoint": GATEWAY},
    )
    parent = f"projects/{os.environ['GOOGLE_CLOUD_PROJECT']}/locations/us-central1"
    queue_name = f"{parent}/queues/{PREFIX}-queue"
    try:
        client.create_queue(request={"parent": parent, "queue": {"name": queue_name}})
        names = [q.name for q in client.list_queues(request={"parent": parent})]
        assert queue_name in names, names
        return "configured (REST transport + AnonymousCredentials + gateway) - create/list queue OK"
    finally:
        try:
            client.delete_queue(request={"name": queue_name})
        except Exception:
            pass


def gcp_scheduler():
    from google.auth.credentials import AnonymousCredentials
    from google.cloud import scheduler_v1

    client = scheduler_v1.CloudSchedulerClient(
        credentials=AnonymousCredentials(),
        transport="rest",
        client_options={"api_endpoint": GATEWAY},
    )
    parent = f"projects/{os.environ['GOOGLE_CLOUD_PROJECT']}/locations/us-central1"
    jobs = list(client.list_jobs(request={"parent": parent}))
    return f"configured (REST transport + AnonymousCredentials + gateway) - list_jobs OK ({len(jobs)} jobs)"


def gcp_memorystore():
    import redis

    host, port = os.environ["REDIS_HOST"].rsplit(":", 1)
    client = redis.Redis(host=host, port=int(port), decode_responses=True)
    key = f"{PREFIX}-redis"
    try:
        assert client.ping()
        client.set(key, "hello memorystore", ex=30)
        value = client.get(key)
        assert value == "hello memorystore", value
        return "plain Redis client (REDIS_HOST) - PING/set/get OK"
    finally:
        try:
            client.delete(key)
        except Exception:
            pass


# --------------------------------------------------------------------------
# AWS - LocalStack
# --------------------------------------------------------------------------

def aws_sts():
    import boto3

    identity = boto3.client("sts").get_caller_identity()
    return f"plain boto3 client - caller={identity['Arn']} account={identity['Account']}"


def aws_s3():
    import boto3

    s3 = boto3.client("s3")
    bucket = f"{PREFIX}-bucket"
    s3.create_bucket(Bucket=bucket)
    try:
        s3.put_object(Bucket=bucket, Key="hello.txt", Body=b"hello boto3")
        data = s3.get_object(Bucket=bucket, Key="hello.txt")["Body"].read()
        keys = [obj["Key"] for obj in s3.list_objects_v2(Bucket=bucket).get("Contents", [])]
        assert data == b"hello boto3", data
        assert keys == ["hello.txt"], keys
        return "plain boto3 client - bucket/put/get/list OK"
    finally:
        try:
            for obj in s3.list_objects_v2(Bucket=bucket).get("Contents", []):
                s3.delete_object(Bucket=bucket, Key=obj["Key"])
            s3.delete_bucket(Bucket=bucket)
        except Exception:
            pass


def aws_dynamodb():
    import boto3

    dynamodb = boto3.client("dynamodb")
    table = f"{PREFIX}-table"
    dynamodb.create_table(
        TableName=table,
        KeySchema=[{"AttributeName": "id", "KeyType": "HASH"}],
        AttributeDefinitions=[{"AttributeName": "id", "AttributeType": "S"}],
        BillingMode="PAY_PER_REQUEST",
    )
    try:
        dynamodb.put_item(TableName=table, Item={"id": {"S": "1"}, "name": {"S": "hello"}})
        item = dynamodb.get_item(TableName=table, Key={"id": {"S": "1"}}).get("Item")
        count = dynamodb.scan(TableName=table)["Count"]
        assert item == {"id": {"S": "1"}, "name": {"S": "hello"}}, item
        assert count == 1, count
        return "plain boto3 client - create/put/get/scan OK"
    finally:
        try:
            dynamodb.delete_table(TableName=table)
        except Exception:
            pass


def aws_sqs():
    import boto3

    sqs = boto3.client("sqs")
    queue_url = sqs.create_queue(QueueName=f"{PREFIX}-queue")["QueueUrl"]
    try:
        sqs.send_message(QueueUrl=queue_url, MessageBody="hello sqs")
        messages = sqs.receive_message(QueueUrl=queue_url, MaxNumberOfMessages=1, WaitTimeSeconds=1).get("Messages", [])
        assert messages and messages[0]["Body"] == "hello sqs", messages
        sqs.delete_message(QueueUrl=queue_url, ReceiptHandle=messages[0]["ReceiptHandle"])
        return "plain boto3 client - create/send/receive/delete message OK"
    finally:
        try:
            sqs.delete_queue(QueueUrl=queue_url)
        except Exception:
            pass


def aws_sns():
    import boto3

    sns = boto3.client("sns")
    arn = sns.create_topic(Name=f"{PREFIX}-topic")["TopicArn"]
    try:
        message_id = sns.publish(TopicArn=arn, Message="hello sns")["MessageId"]
        arns = [topic["TopicArn"] for topic in sns.list_topics().get("Topics", [])]
        assert arn in arns, arns
        return f"plain boto3 client - create/publish/list OK (id={message_id[:10]}...)"
    finally:
        try:
            sns.delete_topic(TopicArn=arn)
        except Exception:
            pass


def aws_secretsmanager():
    import boto3

    secrets = boto3.client("secretsmanager")
    name = f"{PREFIX}-secret"
    secrets.create_secret(Name=name, SecretString=json.dumps({"password": "sdk-test"}))
    try:
        value = secrets.get_secret_value(SecretId=name)["SecretString"]
        assert json.loads(value) == {"password": "sdk-test"}, value
        return "plain boto3 client - create/get OK"
    finally:
        try:
            secrets.delete_secret(SecretId=name, ForceDeleteWithoutRecovery=True)
        except Exception:
            pass


def aws_ssm():
    import boto3

    ssm = boto3.client("ssm")
    name = f"/{PREFIX}/param"
    try:
        ssm.put_parameter(Name=name, Value="hello ssm", Type="String", Overwrite=True)
        value = ssm.get_parameter(Name=name)["Parameter"]["Value"]
        assert value == "hello ssm", value
        return "plain boto3 client - put/get OK"
    finally:
        try:
            ssm.delete_parameter(Name=name)
        except Exception:
            pass


def aws_ec2():
    import boto3

    regions = boto3.client("ec2").describe_regions()["Regions"]
    assert regions, "no regions returned"
    return f"plain boto3 client - describe_regions OK ({len(regions)} regions)"


def aws_eventbridge():
    import boto3

    events = boto3.client("events")
    name = f"{PREFIX}-rule"
    try:
        events.put_rule(Name=name, ScheduleExpression="rate(5 minutes)", State="ENABLED")
        names = [rule["Name"] for rule in events.list_rules().get("Rules", [])]
        assert name in names, names
        return "plain boto3 client - put_rule/list_rules OK"
    finally:
        try:
            events.delete_rule(Name=name, Force=True)
        except Exception:
            pass


def aws_cloudformation():
    import boto3

    cfn = boto3.client("cloudformation")
    name = f"{PREFIX}-stack"
    template = json.dumps(
        {
            "AWSTemplateFormatVersion": "2010-09-09",
            "Resources": {"Bucket": {"Type": "AWS::S3::Bucket"}},
        }
    )
    status = None
    try:
        cfn.create_stack(StackName=name, TemplateBody=template)
        deadline = time.time() + 30
        while time.time() < deadline:
            status = cfn.describe_stacks(StackName=name)["Stacks"][0]["StackStatus"]
            if status != "CREATE_IN_PROGRESS":
                break
            time.sleep(0.5)
        assert status == "CREATE_COMPLETE", status
        return "plain boto3 client - create_stack/describe_stacks OK"
    finally:
        try:
            cfn.delete_stack(StackName=name)
        except Exception:
            pass


def aws_lambda():
    import boto3
    from botocore.exceptions import ClientError

    aws = boto3.client("lambda")
    iam = boto3.client("iam")
    role_name = f"{PREFIX}-role"
    function_name = f"{PREFIX}-fn"
    trust = json.dumps(
        {
            "Version": "2012-10-17",
            "Statement": [
                {
                    "Effect": "Allow",
                    "Principal": {"Service": "lambda.amazonaws.com"},
                    "Action": "sts:AssumeRole",
                }
            ],
        }
    )
    role_arn = iam.create_role(RoleName=role_name, AssumeRolePolicyDocument=trust)["Role"]["Arn"]
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr(
            "index.py",
            "def handler(event, context):\n    return {'message': 'hello lambda', 'input': event}\n",
        )
    created = False
    try:
        aws.create_function(
            FunctionName=function_name,
            Runtime="python3.12",
            Role=role_arn,
            Handler="index.handler",
            Code={"ZipFile": buffer.getvalue()},
            Timeout=10,
        )
        created = True
        deadline = time.time() + 90
        last_error = None
        state = None
        while time.time() < deadline:
            try:
                state = aws.get_function(FunctionName=function_name)["Configuration"].get("State")
                if state == "Failed":
                    raise RuntimeError("Lambda function entered Failed state")
                response = aws.invoke(FunctionName=function_name, Payload=json.dumps({"x": 1}).encode())
                payload = json.loads(response["Payload"].read().decode())
                if payload.get("message") == "hello lambda":
                    return "plain boto3 client - create/warm-up/invoke OK (first invoke can take ~15-60s)"
                last_error = RuntimeError(f"unexpected payload: {payload}")
            except ClientError as exc:
                last_error = exc
            time.sleep(1.5)
        raise RuntimeError(f"Lambda not invokable within 90s (state={state}, last={last_error})")
    finally:
        if created:
            try:
                aws.delete_function(FunctionName=function_name)
            except Exception:
                pass
        try:
            iam.delete_role(RoleName=role_name)
        except Exception:
            pass


GCP_COMMON_TESTS = [
    ("gcp storage", gcp_storage, 45),
    ("gcp bigquery", gcp_bigquery, 45),
    ("gcp pubsub", gcp_pubsub, 45),
    ("gcp firestore", gcp_firestore, 45),
    ("gcp secretmanager", gcp_secretmanager, 45),
    ("gcp kms", gcp_kms, 45),
    ("gcp cloudtasks", gcp_tasks, 45),
    ("gcp cloudscheduler", gcp_scheduler, 45),
]
GCP_LOCALCLOUD_ONLY_TESTS = [
    ("gcp spanner", gcp_spanner, 90),
    ("gcp bigtable", gcp_bigtable, 90),
    ("gcp memorystore (redis)", gcp_memorystore, 30),
]
GCP_TESTS = GCP_COMMON_TESTS + ([] if GCP_PROVIDER == "floci-gcp" else GCP_LOCALCLOUD_ONLY_TESTS)

AWS_TESTS = [
    ("aws sts", aws_sts, 30),
    ("aws s3", aws_s3, 45),
    ("aws dynamodb", aws_dynamodb, 45),
    ("aws sqs", aws_sqs, 45),
    ("aws sns", aws_sns, 45),
    ("aws secretsmanager", aws_secretsmanager, 45),
    ("aws ssm", aws_ssm, 45),
    ("aws ec2", aws_ec2, 45),
    ("aws eventbridge", aws_eventbridge, 45),
    ("aws cloudformation", aws_cloudformation, 60),
    ("aws lambda", aws_lambda, 120),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--gcp-only", action="store_true", help="run only GCP emulator tests")
    group.add_argument("--aws-only", action="store_true", help="run only AWS emulator tests")
    parser.add_argument("--skip-lambda", action="store_true", help="skip the slow Lambda warm-up test")
    args = parser.parse_args()

    do_gcp = not args.aws_only
    do_aws = not args.gcp_only

    if do_gcp and not os.environ.get("GOOGLE_CLOUD_PROJECT"):
        print("Missing GCP environment. Run: source ~/projects/cloud_computing/cloud-lab-app/env.sh", file=sys.stderr)
        return 2
    if do_aws and not os.environ.get("AWS_ENDPOINT_URL"):
        print("Missing AWS environment. Run: source ~/projects/cloud_computing/cloud-lab-app/env.sh", file=sys.stderr)
        return 2

    gcp_name = "Floci GCP" if GCP_PROVIDER == "floci-gcp" else "LocalCloud"
    aws_name = "Floci" if AWS_PROVIDER == "floci" else "LocalStack"
    print(f"Cloud Lab SDK smoke test (prefix: {PREFIX})", flush=True)
    print(f"Providers: GCP={gcp_name} ({GATEWAY}) | AWS={aws_name} ({os.environ.get('AWS_ENDPOINT_URL', 'not set')})", flush=True)

    passed = failed = 0
    if do_gcp:
        print(f"\n--- GCP ({gcp_name}) ---", flush=True)
        for name, fn, limit in GCP_TESTS:
            if run_test(name, fn, limit):
                passed += 1
            else:
                failed += 1
        if GCP_PROVIDER == "floci-gcp":
            print("SKIP  gcp spanner / bigtable / memorystore (not in Floci GCP; available via LocalCloud fallback)", flush=True)
    if do_aws:
        print(f"\n--- AWS ({aws_name}) ---", flush=True)
        for name, fn, limit in AWS_TESTS:
            if name == "aws lambda" and args.skip_lambda:
                print("SKIP  aws lambda (--skip-lambda)", flush=True)
                continue
            if run_test(name, fn, limit):
                passed += 1
            else:
                failed += 1

    print(f"\nSummary: {passed} passed, {failed} failed", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
