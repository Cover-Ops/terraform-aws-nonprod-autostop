# Offline check of the function's selection logic: python test_autostop.py
import os
import sys
import types
from unittest import mock

os.environ.update(TAG_KEY="AutoStop", TAG_VALUE="true")
sys.modules.setdefault("boto3", types.SimpleNamespace(client=lambda _name: mock.MagicMock()))
import autostop  # noqa: E402


def pages(*items):
    p = mock.MagicMock()
    p.paginate.return_value = list(items)
    return p


def run(action, instances, dbs, clusters=(), ec2_error=None):
    autostop.ec2, autostop.rds = mock.MagicMock(), mock.MagicMock()
    autostop.ec2.stop_instances.side_effect = ec2_error
    autostop.ec2.get_paginator.return_value = pages({"Reservations": [{"Instances": instances}]})
    autostop.rds.get_paginator.side_effect = lambda op: pages(
        {"DBInstances": dbs} if op == "describe_db_instances" else {"DBClusters": list(clusters)}
    )
    return autostop.handler({"action": action}, None)


tagged = [{"Key": "AutoStop", "Value": "true"}]
dbs = [
    {"DBInstanceIdentifier": "dev-db", "DBInstanceStatus": "available", "TagList": tagged},
    {"DBInstanceIdentifier": "untagged", "DBInstanceStatus": "available", "TagList": []},
    {"DBInstanceIdentifier": "aurora-1", "DBInstanceStatus": "available", "TagList": tagged, "DBClusterIdentifier": "c"},
    {"DBInstanceIdentifier": "already-stopped", "DBInstanceStatus": "stopped", "TagList": tagged},
]

out = run("stop", [{"InstanceId": "i-1"}], dbs)
assert out == {"done": ["i-1", "dev-db"], "skipped": []}, out
autostop.ec2.stop_instances.assert_called_once_with(InstanceIds=["i-1"])
filters = autostop.ec2.get_paginator.return_value.paginate.call_args.kwargs["Filters"]
assert {"Name": "instance-state-name", "Values": ["running"]} in filters

assert run("start", [], dbs)["done"] == ["already-stopped"]
autostop.rds.start_db_instance.assert_called_once_with(DBInstanceIdentifier="already-stopped")

# One failure doesn't stop the rest, and the run reports the error.
try:
    run("stop", [{"InstanceId": "i-1"}, {"InstanceId": "i-2"}], [], ec2_error=[Exception("denied"), None])
    raise AssertionError("expected RuntimeError")
except RuntimeError as e:
    assert "i-1: denied" in str(e)
assert autostop.ec2.stop_instances.call_count == 2

# #5: Auto Scaling, Spot and instance-store instances are skipped, with a reason.
odd = [
    {"InstanceId": "i-asg", "Tags": [{"Key": "aws:autoscaling:groupName", "Value": "web"}]},
    {"InstanceId": "i-spot", "InstanceLifecycle": "spot"},
    {"InstanceId": "i-store", "RootDeviceType": "instance-store"},
    {"InstanceId": "i-ok", "RootDeviceType": "ebs"},
]
out = run("stop", odd, [])
assert out["done"] == ["i-ok"], out
assert [s.split(":")[0] for s in out["skipped"]] == ["i-asg", "i-spot", "i-store"], out
autostop.ec2.stop_instances.assert_called_once_with(InstanceIds=["i-ok"])

# #5: RDS read replicas, sources of replicas and SQL Server Multi-AZ are skipped.
rdbs = [
    {"DBInstanceIdentifier": "replica", "DBInstanceStatus": "available", "TagList": tagged, "ReadReplicaSourceDBInstanceIdentifier": "src"},
    {"DBInstanceIdentifier": "src", "DBInstanceStatus": "available", "TagList": tagged, "ReadReplicaDBInstanceIdentifiers": ["replica"]},
    {"DBInstanceIdentifier": "mssql", "DBInstanceStatus": "available", "TagList": tagged, "Engine": "sqlserver-se", "MultiAZ": True},
    {"DBInstanceIdentifier": "pg", "DBInstanceStatus": "available", "TagList": tagged, "Engine": "postgres", "MultiAZ": True},
]
out = run("stop", [], rdbs)
assert out["done"] == ["pg"] and len(out["skipped"]) == 3, out

# #5: tagged Aurora clusters stop and start as a whole; untagged and non-Aurora are left alone.
clusters = [
    {"DBClusterIdentifier": "aur", "Status": "available", "Engine": "aurora-postgresql", "TagList": tagged},
    {"DBClusterIdentifier": "docdb", "Status": "available", "Engine": "docdb", "TagList": tagged},
    {"DBClusterIdentifier": "aur-untagged", "Status": "available", "Engine": "aurora-mysql", "TagList": []},
]
assert run("stop", [], [], clusters)["done"] == ["aur"]
autostop.rds.stop_db_cluster.assert_called_once_with(DBClusterIdentifier="aur")

# #5: on a skip date the morning start does nothing; the evening stop still runs.
autostop.SKIP_DATES = {autostop.today()}
assert run("start", [], dbs) == {"done": [], "skipped": ["skip date"]}
autostop.ec2.get_paginator.assert_not_called()
assert run("stop", [{"InstanceId": "i-1"}], [])["done"] == ["i-1"]
autostop.SKIP_DATES = set()
print("ok")
