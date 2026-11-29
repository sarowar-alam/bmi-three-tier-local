# Run the BMI Health Tracker Locally and Expose It with ngrok

Windows PowerShell runbook. PostgreSQL runs in Docker; the backend and frontend run with Node.js; ngrok publishes the frontend on a public HTTPS URL.

```mermaid
flowchart LR
    P["Public browser"] -->|"https://random.ngrok-free.app"| N["ngrok"]
    N -->|"tunnel"| F["Frontend: Vite :5173"]
    F -->|"/api proxy"| B["Backend: Express :3000"]
    B -->|"pg :5432"| D["PostgreSQL in Docker"]
```

| Part | Runs as | Port |
|---|---|---|
| Frontend | `npm run dev` (Vite) in PowerShell | 5173 |
| Backend | `npm run dev` (Express + nodemon) in PowerShell | 3000 |
| Database | Docker container `bmi-db` (`postgres:15`) | 5432 |
| Tunnel | `ngrok http 5173` | public HTTPS URL |

---

## 1. Prerequisites

| Tool | Install | Check |
|---|---|---|
| Docker Desktop (WSL 2 backend) | `winget install --id Docker.DockerDesktop -e` | `docker --version` |
| Node.js 22 LTS | `winget install --id OpenJS.NodeJS.LTS -e` | `node --version` |
| Git | `winget install --id Git.Git -e` | `git --version` |
| ngrok | `winget install --id Ngrok.Ngrok -e` | `ngrok version` |

1. Restart the computer if the Docker Desktop installer asks for it, then start Docker Desktop and wait until it reports **Engine running**.
2. Close and reopen PowerShell after installing, so the new commands are on `PATH`.
3. Confirm Docker works:

```powershell
docker run --rm hello-world
```

4. Create a free ngrok account and copy the authtoken from the ngrok dashboard.

---

## 2. Folders and PowerShell windows

The steps use one folder name and four PowerShell windows.

**`PROJECT_ROOT`** is the folder that directly contains the `app\` folder (the `module-01` folder, or the repository root that holds `app`). Example:

```powershell
cd "C:\path\to\PROJECT_ROOT"
dir app    # must list: backend, database, frontend
```

Every step states the window and the folder it runs in.

| Window | Purpose | Start folder | Runs from | Stays open |
|---|---|---|---|---|
| 1 | Database container, then backend | `PROJECT_ROOT` | `PROJECT_ROOT` for A1, then `app\backend` | Yes (backend) |
| 2 | Checks and API calls | Any | Any | No |
| 3 | Frontend | `PROJECT_ROOT` | `app\frontend` | Yes |
| 4 | ngrok tunnel | Any | Any | Yes |

Dependencies between steps:

- `$DbPassword` (A1) exists only in the window where it was set. The `.env` step (A2) needs it, so **A1 and A2 must run in the same window (Window 1)**.
- The database mount in A1 uses `${PWD}`, so A1 must run in `PROJECT_ROOT`. Running it elsewhere mounts a wrong or empty folder and no table is created.
- `.env` must be created in `app\backend`, because the backend reads it from its working folder.
- `npm install` must run in the folder that holds that tier's `package.json` (`app\backend` or `app\frontend`), once per tier.
- Start order: database, then backend, then frontend, then ngrok.

---

## Part A: Run the application locally

### A1. Start PostgreSQL in Docker

> **Window 1 · Folder: `PROJECT_ROOT`**

```powershell
cd "C:\path\to\PROJECT_ROOT"
```

Store the database password in a PowerShell variable for this session. It is reused in step A2.

```powershell
$DbPassword = Read-Host "Choose a database password (letters and digits only)"
```

Start the container. The migration in `app\database\migrations` runs automatically on first start, and the named volume `bmi-db-data` keeps the data between restarts.

```powershell
docker run --name bmi-db `
  -e POSTGRES_USER=bmi_user `
  -e POSTGRES_PASSWORD=$DbPassword `
  -e POSTGRES_DB=bmi_health `
  -p 5432:5432 `
  -v bmi-db-data:/var/lib/postgresql/data `
  -v "${PWD}/app/database/migrations:/docker-entrypoint-initdb.d:ro" `
  -d postgres:15
```

Verify (Window 1, any folder):

```powershell
docker ps --filter name=bmi-db
docker exec bmi-db psql -U bmi_user -d bmi_health -c "\dt"
```

The container shows `Up`, and the table `measurements` is listed. If the table is missing, see [Troubleshooting](#troubleshooting).

### A2. Configure and start the backend

> **Window 1 (the same window as A1) · Folder: `PROJECT_ROOT`, then `app\backend`**

```powershell
cd app\backend
npm install
```

The prompt now ends in `app\backend`. Create `.env` in this folder. It reuses `$DbPassword` from step A1, so the password is typed only once. If this is a new window, set `$DbPassword` again first, using the same value as in A1.

```powershell
@"
PORT=3000
NODE_ENV=development
DATABASE_URL=postgresql://bmi_user:$DbPassword@localhost:5432/bmi_health
FRONTEND_URL=http://localhost:5173
"@ | Set-Content -Path .env -Encoding ascii
```

`.env` holds a password. It must never be committed (the repository `.gitignore` excludes it).

Start the backend from `app\backend` (leave Window 1 open):

```powershell
npm run dev
```

Expected output:

```text
Server running on port 3000
Environment: development
API: http://localhost:3000/api
[OK] Database connected at: <timestamp>
```

### A3. Verify the backend

> **Window 2 (new window) · Folder: any**

```powershell
Invoke-RestMethod http://localhost:3000/health
```

Expected: `status: ok`.

Create a measurement:

```powershell
Invoke-RestMethod -Method Post -Uri http://localhost:3000/api/measurements `
  -ContentType "application/json" `
  -Body '{"weightKg":70,"heightCm":175,"age":30,"sex":"male","activity":"moderate"}'
```

The response contains `bmi` 22.9, `bmi_category` Normal, `bmr` 1649 and `daily_calories` 2556.

Read it back:

```powershell
Invoke-RestMethod http://localhost:3000/api/measurements
```

### A4. Start the frontend

> **Window 3 (new window) · Folder: `PROJECT_ROOT`, then `app\frontend`**

```powershell
cd "C:\path\to\PROJECT_ROOT"
cd app\frontend
npm install
npm run dev
```

Leave Window 3 open. Open `http://localhost:5173`. The dashboard should load, the form should save a measurement, and the history and trend chart should update.

Confirm the row reached the database (Window 2, any folder):

```powershell
docker exec bmi-db psql -U bmi_user -d bmi_health -c "SELECT id, weight_kg, bmi, bmi_category, measurement_date FROM measurements ORDER BY id DESC LIMIT 5;"
```

The application is now running locally. Continue with Part B only after this works.

---

## Part B: Expose it with ngrok

### B1. Register the authtoken (one time)

> **Window 4 (new window) · Folder: any**

```powershell
ngrok config add-authtoken <YOUR_NGROK_AUTHTOKEN>
```

The authtoken is a secret: do not commit it, paste it into prompts or show it in screenshots.

### B2. Confirm the Vite host allow list

Vite 5 blocks unknown `Host` headers. [vite.config.js](app/frontend/vite.config.js) already allows the ngrok domains:

```js
server: {
  port: 5173,
  allowedHosts: ['.ngrok-free.app', '.ngrok-free.dev'],
  ...
}
```

If the frontend was started before this setting existed, stop it with `Ctrl+C` in Window 3 and run `npm run dev` again from `app\frontend`. If ngrok assigns a different domain (for example a custom or paid domain), add it to the list.

### B3. Start the tunnel

The database, backend and frontend must be running. In **Window 4** (any folder):

```powershell
ngrok http 5173
```

ngrok prints a line like:

```text
Forwarding   https://<random-name>.ngrok-free.app -> http://localhost:5173
```

The tunnel targets the frontend (5173), not the backend. The Vite proxy forwards `/api` to the backend, so the browser stays on one origin and no CORS change is needed.

### B4. Verify

1. Open the `https://` URL in a browser. On the free plan, choose **Visit Site** on the one-time warning page.
2. Open the same URL on a phone using mobile data.
3. Save a measurement and confirm it appears in the history.
4. Open `http://127.0.0.1:4040` (ngrok inspector) and confirm that `/api/measurements` requests returned `200` or `201`.

### B5. Security notes

- The URL is public and the app has no login. Anyone with the link can read and add data.
- Share it only while demonstrating, then stop the tunnel with `Ctrl+C`.
- Never tunnel the database port (5432) or the backend directly.
- Do not enter real personal health data.

---

## Stop and clean up

`docker` commands work from any folder.

| Goal | Command |
|---|---|
| Stop the tunnel, frontend, backend | `Ctrl+C` in each window |
| Stop the database, keep the data | `docker stop bmi-db` |
| Start it again later | `docker start bmi-db` |
| Remove the container, keep the data | `docker rm -f bmi-db` |
| Remove the container and all data | `docker rm -f bmi-db; docker volume rm bmi-db-data` |

If the container is recreated while the volume `bmi-db-data` still exists, PostgreSQL keeps the old data and the old password, and the migration is not run again. Remove the volume to start fresh.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `docker: error during connect` or `cannot find the file specified` | Docker Desktop is not running | Start Docker Desktop and wait for **Engine running** |
| `port is already allocated` on 5432 | A local PostgreSQL service uses the port | Stop that service, or publish a different port (`-p 5433:5432`) and use `5433` in `DATABASE_URL` |
| `container name "/bmi-db" is already in use` | Container from an earlier run | `docker rm -f bmi-db` and run A1 again, or `docker start bmi-db` |
| `\dt` shows no tables | Initialization skipped because the volume already existed, or the mount path was wrong | Run `docker rm -f bmi-db; docker volume rm bmi-db-data`, `cd` to the folder that contains `app\`, repeat A1 |
| Backend: `DATABASE_URL environment variable is not set` | `.env` missing or in the wrong folder | Re-run the `.env` step inside `app\backend` |
| Backend: `password authentication failed` | `$DbPassword` changed after the volume was created | Remove the volume (see cleanup) or use the original password |
| `[WARN] Database connection failed at startup` | Container stopped or wrong port | `docker ps`; check `DATABASE_URL` |
| `$DbPassword` is empty in a new window | Variables are per PowerShell session | Set it again, or write the password directly into `.env` |
| `.env` has odd characters at the start | File saved with a BOM | Recreate it with the `-Encoding ascii` command above |
| `EADDRINUSE :::3000` | Another process uses the port | `Get-NetTCPConnection -LocalPort 3000` to find it, then stop it |
| Frontend: `Failed to load measurements` | Backend not running | Check `Invoke-RestMethod http://localhost:3000/health` |
| `Blocked request. This host is not allowed.` | ngrok domain not in `allowedHosts`, or Vite not restarted | Apply B2 and restart `npm run dev` |
| ngrok: authentication failed (`ERR_NGROK_4018`) | Authtoken not registered | Run B1 |
| ngrok page loads but data is missing | Tunnel points at 3000, not 5173 | Restart with `ngrok http 5173` |
| `npm`, `node` or `ngrok` not recognized | Terminal opened before the install | Close and reopen PowerShell |
