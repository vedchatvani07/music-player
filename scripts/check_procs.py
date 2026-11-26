import subprocess
import csv

res = subprocess.run(['tasklist', '/FO', 'CSV'], capture_output=True, text=True)
reader = csv.reader(res.stdout.strip().splitlines())
for row in reader:
    if len(row) > 0:
        name = row[0].lower()
        if any(x in name for x in ['melo', 'appsdesktop', 'setup', 'music', 'tauri']):
            print(row)
