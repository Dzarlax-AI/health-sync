#!/usr/bin/env python3
"""Refresh only the existing synthetic review tenant; default is an offline dry run.

--apply runs the refresh on the production host over SSH as `ssh vps`, so it
needs a `vps` Host alias in ~/.ssh/config that logs in as root with a key
(no password prompt: BatchMode is on). Check it first with
`ssh -o BatchMode=yes vps true`.
"""

import argparse
from collections import defaultdict
from datetime import datetime, time as day_time, timedelta
import json
import math
from pathlib import Path
import subprocess
import sys
import time
import urllib.error
import urllib.request
from zoneinfo import ZoneInfo


def require_review(identity, metadata):
    if identity.get("username") != "review" or identity.get("is_admin") is not False:
        raise RuntimeError("Refusing to write: expected non-admin review identity")
    if metadata["non_synthetic_points"] != 0:
        raise RuntimeError("Refusing to write: review contains a non-synthetic source")
    if metadata["notification_credentials_present"]:
        raise RuntimeError("Refusing to write: review notifications are configured")


def operation_id(anchor):
    # Change the version when the generated samples change: the server keeps one receipt per id.
    return "review-synthetic-" + anchor + "-v2"


def make_payload(anchor, days=120):
    if not 30 <= days <= 120:
        raise ValueError("History length must be between 30 and 120 days")
    zone = ZoneInfo("Europe/Belgrade")
    end = datetime.strptime(anchor, "%Y-%m-%d").date()
    if end > datetime.now(zone).date():
        raise ValueError("Future anchors are forbidden")
    series = defaultdict(list)
    units = {}
    nights, periods, episodes = [], [], []
    generation = operation_id(anchor)
    for index in range(days):
        date = end - timedelta(days=days - index - 1)
        midnight = datetime.combine(date, day_time(), zone)
        morning, noon = midnight.replace(hour=7, minute=30), midnight.replace(hour=12)
        phase = index * 2 * math.pi / 29
        weekly = index * 2 * math.pi / 7
        total = round(7.3 + .5 * math.sin(phase) + .2 * math.cos(weekly), 2)
        deep, rem, awake = round(1.1 + .15 * math.cos(phase), 2), round(1.5 + .2 * math.sin(weekly), 2), .3
        core = round(total - deep - rem, 2)
        steps = round(8000 + 1800 * math.sin(weekly) + 700 * math.cos(phase))
        rhr, hrv = round(58 - 3 * math.sin(phase), 2), round(54 + 7 * math.sin(phase), 2)

        def add(name, unit, value, stamp=noon, source="ReviewSeed Apple Watch"):
            units[name] = unit
            series[name].append({"date": stamp.strftime("%Y-%m-%d %H:%M:%S %z"),
                                 "Avg" if name == "heart_rate" else "qty": round(value, 2),
                                 "source": source})

        for name, value in [("sleep_total", total), ("night_sleep_total", total),
                            ("sleep_deep", deep), ("sleep_rem", rem),
                            ("sleep_core", core), ("sleep_awake", awake)]:
            add(name, "hr", value, midnight)
        add("step_count", "count", steps, source="ReviewSeed iPhone")
        add("active_energy", "kcal", 360 + steps * .015)
        add("basal_energy_burned", "kcal", 1650)
        add("apple_exercise_time", "min", 35 + 12 * math.sin(weekly))
        add("walking_running_distance", "km", steps * .00072, source="ReviewSeed iPhone")
        add("time_in_daylight", "min", 35 + steps * .004)
        add("heart_rate_variability", "ms", hrv, morning)
        add("resting_heart_rate", "count/min", rhr, morning)
        for stamp, offset in [(morning, 7), (noon, 18), (noon.replace(hour=14), 10)]:
            add("heart_rate", "count/min", rhr + offset, stamp)
        add("blood_oxygen_saturation", "%", 97.2 + .4 * math.cos(phase), morning)
        add("respiratory_rate", "br/min", 15.8 + .3 * math.sin(weekly), morning)
        add("vo2_max", "ml/kg/min", 42 + 1.5 * math.sin(phase))
        add("walking_heart_rate_average", "count/min", rhr + 28)
        period = {"wake_date": date.isoformat(), "source_epoch": "ReviewSeed.synthetic.v1",
                  "capture_completeness": "complete", "sync_generation": generation,
                  "covered_interval_start": (noon - timedelta(days=1)).isoformat(),
                  "covered_interval_end": noon.isoformat()}
        periods.append(period)
        nights.append({**period, "metric_date": midnight.strftime("%Y-%m-%d %H:%M:%S %z"),
                       "source": "ReviewSeed Apple Watch"})
        finish = midnight.replace(hour=7)
        start = finish - timedelta(hours=total)
        # The server reads night values only from samples inside the sleep episode. Heart rate needs
        # 24 of them spread over the night and HRV needs 3, or 4 for full quality. The wrist temperature is absolute.
        for minute in range(5, int(total * 60), 12):
            part = minute / (total * 60)
            add("heart_rate", "count/min", rhr + 2 - 5 * math.sin(math.pi * part) + 1.5 * math.sin(minute / 17),
                start + timedelta(minutes=minute))
        for step in range(6):
            stamp = start + timedelta(minutes=30 + step * 65)
            add("heart_rate_variability", "ms", hrv + 4 * math.sin(step * 1.9 + index), stamp)
            add("respiratory_rate", "br/min", 14.6 + .3 * math.sin(weekly) + .4 * math.sin(step + index), stamp)
            add("blood_oxygen_saturation", "%", 96.6 + .4 * math.cos(phase) + .5 * math.sin(step * 1.3 + index), stamp)
        add("wrist_temperature", "degC", 35.6 + .12 * math.sin(weekly), start + timedelta(minutes=10))
        episodes.append({"wake_date": date.isoformat(), "start": start.isoformat(),
                         "end": finish.isoformat(), "source": "ReviewSeed Apple Watch",
                         "source_epoch": period["source_epoch"], "sync_generation": generation})
    return {"data": {"metrics": [{"name": name, "units": units[name], "data": points}
                                 for name, points in series.items()],
                     "night_sleep_coverage": nights, "sleep_period_coverage": periods,
                     "completed_sleep_episodes": episodes}}


def remote_apply(anchor, days):
    def inspect(name):
        return json.loads(subprocess.check_output(["docker", "inspect", name], text=True))[0]

    app = inspect("health-health-receiver-1")
    env = dict(item.split("=", 1) for item in app["Config"]["Env"] if "=" in item)
    if env.get("TENANT_DB_ISOLATION_ENABLED") != "true":
        raise RuntimeError("Tenant database isolation must be enabled")
    if env.get("TELEGRAM_TOKEN") or env.get("TELEGRAM_CHAT_ID"):
        raise RuntimeError("Refusing notification fallback credentials")
    pg = inspect("infra-postgres-1")
    pg_env = dict(item.split("=", 1) for item in pg["Config"]["Env"] if "=" in item)
    pg_user = pg_env.get("POSTGRES_USER", "postgres")

    def sql(query):
        result = subprocess.run(["docker", "exec", "infra-postgres-1", "psql", "-U", pg_user,
                                 "-d", pg_env.get("POSTGRES_DB", pg_user), "-At", "-v",
                                 "ON_ERROR_STOP=1", "-c", query], capture_output=True, text=True, check=True)
        return json.loads(result.stdout)

    def metadata():
        return sql("""SELECT json_build_object(
            'points',(SELECT count(*) FROM health_review.metric_points),
            'non_synthetic_points',(SELECT count(*) FROM health_review.metric_points WHERE source NOT LIKE 'ReviewSeed%'),
            'latest',(SELECT max(date) FROM health_review.metric_points),
            'notification_credentials_present',(SELECT EXISTS(SELECT 1 FROM health_review.settings
                WHERE key IN ('telegram_token','telegram_chat_id') AND coalesce(value,'')<>'')));""")

    # Any network of the container works: the host reaches all of them.
    addresses = [net["IPAddress"] for net in app["NetworkSettings"]["Networks"].values() if net.get("IPAddress")]
    if not addresses:
        raise RuntimeError("The receiver has no network address")
    internal = "http://" + addresses[0] + ":8080"

    def request(base, path, key, body=None, extra=None):
        headers = {"X-API-Key": key, "Accept": "application/json", **(extra or {})}
        data = None if body is None else json.dumps(body).encode()
        if data is not None:
            headers["Content-Type"] = "application/json"
        with urllib.request.urlopen(urllib.request.Request(base + path, headers=headers, data=data), timeout=45) as response:
            return json.load(response)

    key = request(internal, "/api/admin/users/review/api-key", env["API_KEY"])["api_key"]
    identity = request("https://health.dzarlax.dev", "/api/settings", key)
    before = metadata()
    require_review(identity, before)
    try:
        request("https://health.dzarlax.dev", "/api/admin/users", key)
    except urllib.error.HTTPError as error:
        if error.code != 403:
            raise RuntimeError("Unexpected admin denial status") from None
    else:
        raise RuntimeError("Review key unexpectedly has admin access")
    payload = make_payload(anchor, days)
    latest_stamp = max(datetime.strptime(point["date"], "%Y-%m-%d %H:%M:%S %z")
                       for metric in payload["data"]["metrics"] for point in metric["data"])
    if latest_stamp > datetime.now(latest_stamp.tzinfo):
        raise RuntimeError("Generated samples must not be in the future")
    operation = operation_id(anchor)
    existing = sql("SELECT coalesce(json_agg(json_build_object('id',id,'state',processing_status)),'[]'::json) "
                   "FROM health_review.health_records WHERE automation_id='" + operation + "';")
    if existing:
        if len(existing) != 1:
            raise RuntimeError("Multiple prior receipts require inspection; no retry performed")
        receipt = {"id": existing[0]["id"], "status": "existing"}
    else:
        receipt = request("https://health.dzarlax.dev", "/health", key, payload,
                          {"automation-name": "synthetic review tenant refresh", "automation-id": operation})
    record_id = receipt.get("id")
    if not isinstance(record_id, int):
        raise RuntimeError("Missing delivery receipt; do not retry blindly")
    print(json.dumps({"stage": "accepted", "receipt": receipt, "before": before}), flush=True)
    deadline = time.monotonic() + 240
    while time.monotonic() < deadline:
        processing = sql("SELECT json_build_object('state',processing_status,'error_present',"
                         "coalesce(processing_error,'')<>'') FROM health_review.health_records WHERE id=" + str(record_id))
        if processing["state"] == "complete":
            break
        if processing["state"] == "failed" or processing["error_present"]:
            raise RuntimeError("Accepted record failed processing; inspect without resubmitting")
        time.sleep(3)
    else:
        raise RuntimeError("Record processing unconfirmed; do not resubmit")
    after = metadata()
    require_review(identity, after)
    if not after["latest"].startswith(anchor):
        raise RuntimeError("Expected anchor date is not yet present")
    metrics = request("https://health.dzarlax.dev", "/api/metrics", key)
    print(json.dumps({"stage": "complete", "receipt_id": record_id, "after": after,
                      "metric_series": len(metrics), "key_unchanged": key == request(
                          internal, "/api/admin/users/review/api-key", env["API_KEY"])["api_key"]}), flush=True)


def iso_date(value):
    if datetime.strptime(value, "%Y-%m-%d").date().isoformat() != value:
        raise argparse.ArgumentTypeError("anchor must be YYYY-MM-DD")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--anchor", type=iso_date, default=datetime.now(ZoneInfo("Europe/Belgrade")).date().isoformat())
    parser.add_argument("--days", type=int, default=120)
    parser.add_argument("--apply", action="store_true", help="write on the production host via `ssh vps`")
    parser.add_argument("--remote-apply", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.remote_apply:
        remote_apply(args.anchor, args.days)
    elif args.apply:
        subprocess.run(["ssh", "-o", "BatchMode=yes", "vps", "python3", "-", "--remote-apply", "--anchor", args.anchor,
                        "--days", str(args.days)], input=Path(__file__).read_bytes(), check=True)
    else:
        payload = make_payload(args.anchor, args.days)
        print(json.dumps({"mode": "offline_dry_run", "days": args.days, "anchor": args.anchor,
                          "metric_series": len(payload["data"]["metrics"]),
                          "points": sum(len(item["data"]) for item in payload["data"]["metrics"]),
                          "bytes": len(json.dumps(payload).encode())}))


if __name__ == "__main__":
    try:
        main()
    except (urllib.error.HTTPError, urllib.error.URLError) as error:
        print("Review refresh failed; transport status:", getattr(error, "code", "network_error"), file=sys.stderr)
        raise SystemExit(1)
