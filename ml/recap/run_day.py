from dotenv import load_dotenv
from supabase import create_client
from pathlib import Path
import sys
import tempfile
from upload import connect
from upload import save_recap
from datetime import date as Date, datetime 
from upload import signed_url
import os
from stitch import stitch
import argparse
import time

import csv


HERE = Path(__file__).resolve().parent
BUCKET = "footage"

def day_is_ready(sb, user_id, date):
    """
    This function verifies whether every step in the pipeline has successfully finished, including whether
    the chunk was uploaded, whether it was split into 5 seconds, and that each has a score. It
    verifies the window is ready to be stitched using the Stitch function.
    """

    response = sb.table("chunks").select("id, status").eq("user_id", str(user_id)).eq("date", str(date)).execute()
    data = response.data
    if len(data) == 0:
        return False
    ins = []
    for row in data:
        if row["status"] == "uploaded":
            return False
        if row["status"] in("split", "scored", "recap_ready"):
            ins.append(row["id"])
    if not ins:
        return False
    
    other_data = sb.table("windows").select("chunk_id, score").in_("chunk_id", ins).execute().data
    if not other_data:
        return False
    for row in other_data:
        if row["score"] is None:
            return False
    return True

    

def build_inputs(sb, user_id, date, folder):

    """
    Downloads all split data from chunks and matches chunk_id from windows with the id from chunks. Writes folder/scores.csv with columns that include the respective video, start_seconds, end_seconds, and store for stitch.py

    Returns: 
    Tuple: tuple with the general scores.csv file inside folder and chunk_ids.
    """
    data = sb.table("chunks").select("id, user_id, date, storage_path").eq("user_id", str(user_id)).eq("date", str(date)).in_("status", ["split", "scored", "recap_ready"]).execute().data
    dct = {}

    for row in data:
        if row["storage_path"]:
            temp_storage_path = row["storage_path"]
            path = Path(folder) / Path(temp_storage_path).name

            path.write_bytes(sb.storage.from_(BUCKET).download(
            temp_storage_path))
            dct[row["id"]] = Path(temp_storage_path).name

    csv_path = Path(folder) / "scores.csv"
    with open(csv_path, "w", newline="") as file:
        writer = csv.writer(file)
        writer.writerow(["video", "start_seconds", "end_seconds", "score"])
    #do first row first
        if dct:    
            windows = sb.table("windows").select("chunk_id, start_seconds, end_seconds, score").in_("chunk_id", list(dct.keys())).execute().data

            for row in windows:
                video = dct[row["chunk_id"]]
                strt_sec = row["start_seconds"]
                end_sec = row["end_seconds"]
                score = row["score"]

                writer.writerow([video, strt_sec, end_sec, score])
           
    return csv_path, list(dct.keys())






# For iOS: show_link added for ml/run_pipeline.py
def run_day(sb, user_id, date, show_link=True):
    # show_link=False for ml/run_pipeline.py: GitHub Actions logs of this public repo are public.

    if not day_is_ready(sb, user_id, date):
        print(f"day is not ready for {user_id} on {date}")
        return
    with tempfile.TemporaryDirectory() as temp_file:
            folder = Path(temp_file)
            # folder.mkdir(parents=True, exist_ok=True)
    
            scores_csv, chunk_ids = build_inputs(sb, user_id, date, folder)
    
            out_path = folder / "recap.mp4"
            stitch(scores_csv, folder, out_path)
            
            storage_path = save_recap(user_id, date, out_path, sb=sb)

          
            sb.table("chunks").update({"status" : "recap_ready"}).eq("user_id", user_id).eq("date", date).in_("id", chunk_ids).execute()

            if show_link:
                print(signed_url(storage_path, sb=sb))
            
            return storage_path



            
    
    
# For iOS: moved out of the --loop code so ml/run_pipeline.py can reuse it
def due_days(client):
    """(user_id, date) pairs whose recap is missing or older than their newest upload,
    and whose footage is fully scored. Used by --loop and by ml/run_pipeline.py."""
    #find days that will need a recap
    chunks = client.table("chunks").select("user_id, date, created_at").execute().data
    recaps = client.table("recaps").select("user_id, date, created_at").execute().data

    empty = {}
    for row in chunks:
        key = (row["user_id"], row["date"])
        ts = datetime.fromisoformat(row["created_at"])
        if key not in empty or ts > empty[key]:
            empty[key] = ts

    created_dct = {}
    for row in recaps:
        key = (row["user_id"], row["date"])
        created_dct[key] = datetime.fromisoformat(row["created_at"])

    due = []
    for i in empty.keys():
        if i not in created_dct or empty[i] > created_dct[i]:
            user_id, date = i
            if day_is_ready(client, user_id, date):
                due.append((user_id, date))
    return due


if __name__ == "__main__":
    
    ap = argparse.ArgumentParser(description = "Generate a daily recap")

    ap.add_argument("user_id", nargs='?', help="The user's id from the Supabase Auth")
    ap.add_argument("date", nargs='?', help="the date of the video recap YYYY-MM-DD")
    ap.add_argument("--loop", action="store_true", help="loops through each recap video to add new footage")

    args = ap.parse_args()
    client = connect()

    if args.loop:

        if args.user_id or args.date:
            ap.error("Do not pass user_id or date using --loop")

        # For iOS: uses due_days() now
        while True:
            for user_id, date in due_days(client):
                run_day(client, user_id, date)
            time.sleep(60)
                
    elif args.user_id and args.date:
        path = run_day(client, args.user_id, args.date)
        
        if path:
            print(f"uploaded to recaps/{path}")
            print(f"Path is: {path}")
    else:
        ap.error("No valid loop provided or no valid user_id or date provided. ")
        

        
        
    
        
    