# Run the App Locally and with ngrok: Manual Steps

Plain step-by-step guide for Windows PowerShell. PostgreSQL runs in Docker, the backend and frontend run with Node.js, and ngrok gives the app a public URL.

> Prefer one command? The automated version is in [NGROK-IMPLEMENTATION.md](NGROK-IMPLEMENTATION.md) and uses `Start-BmiApp.ps1`.

## What runs where

| Part | How it runs | Port |
|---|---|---|
| Database | Docker container `bmi-db` | 5432 |
| Backend | `npm run dev` | 3000 |
| Frontend | `npm run dev` | 5173 |
| Public URL | `ngrok http 5173` | - |

## Before you start

- [ ] Docker Desktop is running (wait for **Engine running**)
- [ ] Node.js is installed: `node --version`
- [ ] ngrok is installed: `ngrok version`
- [ ] You have a free ngrok account and your authtoken

**Project folder** means the folder that contains the `app` folder. Every window below starts there:

```powershell
cd "<project folder>"
dir app
```

`dir app` must list `backend`, `database` and `frontend`.

## PowerShell windows

| Window | Used for | Stays open |
|---|---|---|
| 1 | Database, settings file, tests | No |
| 2 | Backend | Yes |
| 3 | Frontend | Yes |
| 4 | ngrok | Yes |

---

## Part 1: Run locally

### Step 1. Start the database

**Window 1** (project folder)

Choose a password. This variable only lives in this window, and Step 2 uses it.

```powershell
$DbPassword = Read-Host "Choose a database password (letters and digits only)"
```

Start PostgreSQL:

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

Check it (wait about 10 seconds first):

```powershell
docker exec bmi-db psql -U bmi_user -d bmi_health -c "\dt"
```

You should see the table `measurements`.

### Step 2. Create the backend settings file

**Window 1** (same window, project folder)

```powershell
@"
PORT=3000
NODE_ENV=development
DATABASE_URL=postgresql://bmi_user:$DbPassword@localhost:5432/bmi_health
FRONTEND_URL=http://localhost:5173
"@ | Set-Content -Path app\backend\.env -Encoding ascii
```

This file contains your password. Never commit it.

### Step 3. Start the backend

**Window 2** (new window)

```powershell
cd "<project folder>\app\backend"
npm install
npm run dev
```

You should see:

```text
Server running on port 3000
[OK] Database connected at: ...
```

Leave this window open.

### Step 4. Test the backend

**Window 1**

```powershell
Invoke-RestMethod http://localhost:3000/health
```

Expected: `status: ok`

Add a test measurement:

```powershell
Invoke-RestMethod -Method Post -Uri http://localhost:3000/api/measurements `
  -ContentType "application/json" `
  -Body '{"weightKg":70,"heightCm":175,"age":30,"sex":"male","activity":"moderate"}'
```

Expected: `bmi` 22.9, `bmi_category` Normal, `bmr` 1649, `daily_calories` 2556.

### Step 5. Start the frontend

**Window 3** (new window)

```powershell
cd "<project folder>\app\frontend"
npm install
npm run dev
```

Leave this window open.

### Step 6. Open the app

Open `http://localhost:5173` in a browser. Save a measurement and check that it appears in the history and the chart.

The app now runs locally. Continue only when this works.

---

## Part 2: Share it with ngrok

### Step 7. Save your ngrok authtoken (one time)

**Window 4** (new window, any folder)

Get the token from the ngrok dashboard (**Your Authtoken**), then run the command with your real token in place of the placeholder:

```powershell
ngrok config add-authtoken <YOUR_NGROK_AUTHTOKEN>
```

The token is a secret. Do not commit it or share it.

### Step 8. Start the tunnel

**Window 4**

```powershell
ngrok http 5173
```

Find the line that starts with `Forwarding`:

```text
Forwarding   https://<random-name>.ngrok-free.app -> http://localhost:5173
```

Copy the `https://` address.

### Step 9. Test the public URL

1. Open the `https://` address in a browser. On the free plan, click **Visit Site**.
2. Save a measurement. It should appear in the history.
3. Optional: open `http://127.0.0.1:4040` to see the requests that passed through the tunnel.

Anyone with the link can use the app, so stop the tunnel when you finish.

---

## Stop everything

| What | How |
|---|---|
| ngrok, frontend, backend | Press `Ctrl+C` in Windows 4, 3 and 2 |
| Database (keep data) | `docker stop bmi-db` |
| Database (start again) | `docker start bmi-db` |
| Database (delete container and data) | `docker rm -f bmi-db; docker volume rm bmi-db-data` |

---

## Problems and fixes

| Problem | Fix |
|---|---|
| `docker: error during connect` | Start Docker Desktop and wait for **Engine running** |
| `port is already allocated` (5432) | Another PostgreSQL is using it. Stop it, or use `-p 5433:5432` and change `5432` to `5433` in the settings file |
| `container name "/bmi-db" is already in use` | `docker rm -f bmi-db`, then repeat Step 1 (or `docker start bmi-db` to reuse it) |
| `\dt` shows no tables | `docker rm -f bmi-db; docker volume rm bmi-db-data`, then repeat Step 1 from the project folder |
| `DATABASE_URL environment variable is not set` | Repeat Step 2 from the project folder |
| `password authentication failed` | The database was created with another password. Delete the container and volume (see above) and repeat from Step 1 |
| `$DbPassword` is empty | Variables are per window. Run the `Read-Host` line again in that window, using the same password |
| `EADDRINUSE :::3000` | Something already uses port 3000. Find it with `Get-NetTCPConnection -LocalPort 3000`, then stop it |
| Page shows `Failed to load measurements` | The backend is not running. Check Window 2 |
| `Blocked request. This host is not allowed.` | Add the ngrok domain to `allowedHosts` in `app\frontend\vite.config.js` and restart the frontend |
| ngrok `ERR_NGROK_4018` | Repeat Step 7 with the correct token |
| ngrok page loads but no data | The tunnel must point to `5173`, not `3000` |
| `npm`, `node` or `ngrok` not recognized | Close and reopen PowerShell |
