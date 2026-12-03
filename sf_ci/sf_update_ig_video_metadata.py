import os
import boto3
import yaml
import pandas as pd
from io import StringIO


# --- Config ---
BUCKET = "water-visualizations-prod-website"
SF_PATH = "visualizations/current_conditions/streamflow/"
METADATA_KEY = "metadata/sf_ig_video_metadata.csv"
CONFIG_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "config", "sf_current_conditions.yaml")

with open(CONFIG_FILE, "r") as file:
    params = yaml.safe_load(file)


def list_existing_keys(s3_client, bucket, prefix):
    """List all keys under a prefix, handling pagination."""
    keys = set()
    paginator = s3_client.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
        for obj in page.get("Contents", []):
            keys.add(obj["Key"])
    return keys

s3 = boto3.client("s3")

# Read monthly video metadata, the month list is maintained by hand
obj = s3.get_object(Bucket=BUCKET, Key=SF_PATH + METADATA_KEY)
meta = pd.read_csv(obj["Body"], dtype=str, keep_default_na=False)

# List videos that exist on s3
existing_keys = list_existing_keys(s3, BUCKET, SF_PATH + os.path.dirname(params["video_prefix"]) + "/")

# Fill in the video column for each monthly video layout, "NA" if not on s3
for layout in params["layouts"].values():
    if layout["static"] == True and layout["monthly_video"] == True:
        videos = [params["video_prefix"] + layout["prefix"] + month + ".mp4" for month in meta["month"]]
        meta[layout["video_metadata_column"]] = [
            video if SF_PATH + video in existing_keys else "NA" for video in videos
        ]

print(meta.to_string(index=False))

# Write back
buf = StringIO()
meta.to_csv(buf, index=False)
s3.put_object(Bucket=BUCKET, Key=SF_PATH + METADATA_KEY, Body=buf.getvalue())
