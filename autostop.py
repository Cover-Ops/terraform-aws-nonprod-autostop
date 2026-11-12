"""Stop or start EC2 instances, RDS instances and Aurora clusters that carry the auto-stop tag.

EventBridge Scheduler calls this with {"action": "stop"} or {"action": "start"}.
Anything AWS cannot stop safely is skipped with a reason in the log (#5).
"""
import datetime
import os

import boto3

KEY, VALUE = os.environ["TAG_KEY"], os.environ["TAG_VALUE"]
# Dates (YYYY-MM-DD, in TIMEZONE) when the morning start is skipped: holidays (#5).
SKIP_DATES = {d.strip() for d in os.environ.get("SKIP_DATES", "").split(",") if d.strip()}
TIMEZONE = os.environ.get("TIMEZONE", "Asia/Kolkata")
ec2, rds = boto3.client("ec2"), boto3.client("rds")


def today():
    from zoneinfo import ZoneInfo  # only needed when skip dates are set

    return datetime.datetime.now(ZoneInfo(TIMEZONE)).date().isoformat()


def ec2_skip(instance):
    """Why this instance must not be stopped, or None (#5)."""
    tags = {t["Key"]: t["Value"] for t in instance.get("Tags", [])}
    if "aws:autoscaling:groupName" in tags:
        return "in an Auto Scaling group, which would replace it: scale the group to zero instead"
    if instance.get("InstanceLifecycle") == "spot":
        return "a Spot instance"
    if instance.get("RootDeviceType") == "instance-store":
        return "instance-store root volume, which cannot be stopped"
    return None


def rds_skip(db):
    if db.get("ReadReplicaSourceDBInstanceIdentifier") or db.get("ReadReplicaSourceDBClusterIdentifier"):
        return "a read replica, which RDS cannot stop"
    if db.get("ReadReplicaDBInstanceIdentifiers"):
        return "has read replicas, so RDS cannot stop it"
    if db.get("Engine", "").startswith("sqlserver") and db.get("MultiAZ"):
        return "SQL Server Multi-AZ, which RDS cannot stop"
    return None


def handler(event, _context):
    action = event["action"]
    stop = action == "stop"
    done, skipped, failed = [], [], []

    if not stop and SKIP_DATES and today() in SKIP_DATES:
        print({"action": action, "skipped": f"{today()} is in skip_dates: nothing started"})
        return {"done": [], "skipped": ["skip date"]}

    def act(name, call):
        try:
            call()
            done.append(name)
        except Exception as e:  # keep going; report at the end
            failed.append(f"{name}: {e}")

    pages = ec2.get_paginator("describe_instances").paginate(Filters=[
        {"Name": f"tag:{KEY}", "Values": [VALUE]},
        {"Name": "instance-state-name", "Values": ["running" if stop else "stopped"]},
    ])
    for page in pages:
        for reservation in page["Reservations"]:
            for instance in reservation["Instances"]:
                iid = instance["InstanceId"]
                why = ec2_skip(instance)
                if why:
                    skipped.append(f"{iid}: {why}")
                    continue
                fn = ec2.stop_instances if stop else ec2.start_instances
                act(iid, lambda: fn(InstanceIds=[iid]))

    for page in rds.get_paginator("describe_db_instances").paginate():
        for db in page["DBInstances"]:
            tags = {t["Key"]: t["Value"] for t in db.get("TagList", [])}
            # Aurora instances stop with their cluster, handled below.
            if tags.get(KEY) != VALUE or "DBClusterIdentifier" in db:
                continue
            if db["DBInstanceStatus"] != ("available" if stop else "stopped"):
                continue
            name = db["DBInstanceIdentifier"]
            why = rds_skip(db)
            if why:
                skipped.append(f"{name}: {why}")
                continue
            fn = rds.stop_db_instance if stop else rds.start_db_instance
            act(name, lambda: fn(DBInstanceIdentifier=name))

    # Aurora: tag the cluster, not its instances (#5). DocumentDB and Neptune share this API: left alone.
    for page in rds.get_paginator("describe_db_clusters").paginate():
        for cl in page["DBClusters"]:
            tags = {t["Key"]: t["Value"] for t in cl.get("TagList", [])}
            if tags.get(KEY) != VALUE or not cl.get("Engine", "").startswith("aurora"):
                continue
            if cl["Status"] != ("available" if stop else "stopped"):
                continue
            name = cl["DBClusterIdentifier"]
            if cl.get("EngineMode") == "serverless" or cl.get("ReplicationSourceIdentifier"):
                skipped.append(f"{name}: Aurora Serverless v1 or a replica cluster, which RDS cannot stop")
                continue
            fn = rds.stop_db_cluster if stop else rds.start_db_cluster
            act(name, lambda: fn(DBClusterIdentifier=name))

    print({"action": action, "done": done, "skipped": skipped, "failed": failed})
    if failed:
        raise RuntimeError(f"{len(failed)} resource(s) failed: {failed}")
    return {"done": done, "skipped": skipped}
