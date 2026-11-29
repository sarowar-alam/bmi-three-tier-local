# Module 1, Live Class 1: Course Overview, Lab and AI Workspace Setup

This document is a complete, self-contained guide to the first live class of the *AI Native DevOps* course. It covers the course roadmap, the single three-tier application used in every module, onboarding to a cloud account and Git, setting up AI tooling safely, and running the application locally and over a public URL.

## Table of Contents

1. [Overview](#1-overview)
2. [Course Roadmap](#2-course-roadmap)
3. [The Project: BMI Health Tracker](#3-the-project-bmi-health-tracker)
4. [Prerequisites](#4-prerequisites)
5. [Cloud Account Onboarding (AWS)](#5-cloud-account-onboarding-aws)
6. [Git Repository Onboarding](#6-git-repository-onboarding)
7. [AI Workspace Setup](#7-ai-workspace-setup)
8. [Safe AI Usage Rules](#8-safe-ai-usage-rules)
9. [Run the Application Locally](#9-run-the-application-locally)
10. [Expose the Application with ngrok](#10-expose-the-application-with-ngrok)
11. [Troubleshooting](#11-troubleshooting)
12. [Completion Checklist](#12-completion-checklist)
13. [What Comes Next](#13-what-comes-next)

---

## 1. Overview

| Item | Detail |
|---|---|
| Course | AI Native DevOps: From Fundamentals to Advanced Practices |
| Module | 1. DevOps in the AI Era: Setup and Role Map |
| Session | Live Class 1: Course Overview, Lab and AI Workspace Setup |
| Project thread | My First Live Website |

**Topics covered**

- Course roadmap and the single three-tier project used across all modules
- Cloud account and Git repository onboarding
- An AI coding assistant in the IDE and an AI agent in the terminal
- Safe AI usage rules: never paste secrets, verify every command, review every change
- Running the DevOps demo application locally and exposing it with ngrok

**Goal:** the application runs locally, is reachable through a public ngrok URL, and a personal AI usage rules file is committed to the repository.

**Outcome:** a working local lab, a configured cloud account, a Git repository, two AI tools, and a committed AI usage rules file. Every later module builds on this setup.

---

## 2. Course Roadmap

![Course roadmap: one application, three homes](RoadMap.png)

The course is 22 modules (one per week), 44 live classes and 4 exam weeks across 26 weeks, grouped into 5 milestones.

| Milestone | Modules | Focus |
|---|---|---|
| 1. Foundations | M1 to M4 | AI workspace, Linux, AWS, Git, three-tier deployment on one instance |
| 2. Automate and Observe | M5 to M9 | CI/CD, observability, VPC, Terraform, auto scaling |
| 3. Containers, Kubernetes and Platform | M10 to M14 | Docker, Kubernetes (EKS), Helm, GitOps, platform engineering |
| 4. Secure, Reliable and AI-Native Operations | M15 to M19 | DevSecOps, SRE, FinOps, agentic DevOps, LLMOps |
| 5. Cloud Mastery and Capstone | M20 to M22 | AWS deep dive, capstone build, demo day |

Exam weeks follow Modules 4, 9, 14 and 19.

### One application, three homes

A single application travels through the whole course. Its code stays the same; only the platform around it changes.

| Stage | Modules | Where the application runs | What is learned |
|---|---|---|---|
| 1. Local | M1 | A developer machine | Run the app, set up the lab and AI tooling |
| 2. Virtual machines on AWS EC2 | M2 to M4 | EC2 instance(s) with Nginx, Node.js, PostgreSQL | Linux, security groups, IAM, DNS, HTTPS, three-tier deployment |
| 2b. Automated and hardened | M5 to M9 | EC2 in a VPC behind a load balancer | CI/CD, monitoring, Terraform, auto scaling |
| 3. Docker | M10 | Containers on EC2 | Dockerfiles, Compose, image scanning |
| 4. Kubernetes | M11 to M13 | Amazon EKS | Deployments, StatefulSets, Ingress, Helm, GitOps |
| 5. Secure, reliable, AI-enabled | M15 to M19 | EKS | Security gates, SLOs, cost control, an AI feature |
| 6. Capstone | M20 to M22 | Production | End-to-end, production-ready delivery |

How the course works:

- **One project, end to end.** The same three-tier application is deployed on a VM, automated, containerized and run on Kubernetes.
- **AI in every module.** Each use of AI is paired with a verification step.
- **Judgment over typing.** Reviewing plans and catching bad AI output matter more than typing speed.
- **Cost-safe labs.** Budgets and billing alarms are mandatory from Module 2, and every lab ends with a teardown step.

---

## 3. The Project: BMI Health Tracker

The BMI Health Tracker accepts weight, height, age, sex and activity level, calculates BMI, BMI category, basal metabolic rate (BMR) and daily calorie needs, stores each measurement, and charts the BMI trend over time.

### 3.1 Architecture

```mermaid
flowchart LR
    B["Browser"] -->|"HTTP :5173"| F["Tier 1: Frontend<br/>React 18 + Vite"]
    F -->|"/api proxy"| A["Tier 2: Backend<br/>Node.js + Express :3000"]
    A -->|"pg connection pool<br/>:5432"| D["Tier 3: PostgreSQL<br/>measurements table"]
```

| Tier | Component | Technology | Local port | Responsibility |
|---|---|---|---|---|
| 1. Web | Frontend | React 18, Vite 5, Axios, Chart.js | 5173 | User interface; calls the API through relative `/api` URLs |
| 2. App | Backend | Node.js, Express 4, `pg`, `cors`, `dotenv` | 3000 | Validation, BMI/BMR/calorie calculation, REST API |
| 3. Data | Database | PostgreSQL | 5432 | Stores measurements |

The browser only talks to the frontend. In development, Vite proxies every request under `/api` to `http://localhost:3000` (see [vite.config.js](app/frontend/vite.config.js)). In later modules Nginx takes over that role.

### 3.2 Repository layout

```text
app/
  backend/
    package.json
    .env.example              Environment variable template
    src/
      server.js               Express setup, CORS, /health, error handlers
      routes.js               REST endpoints under /api
      calculations.js         BMI, BMR and calorie logic
      db.js                   PostgreSQL connection pool
  database/
    migrations/
      001_create_measurements.sql
  frontend/
    package.json
    vite.config.js            Dev server port and /api proxy
    index.html
    src/
      main.jsx, App.jsx, api.js, index.css
      components/
        MeasurementForm.jsx   Input form
        TrendChart.jsx        BMI trend chart
```

### 3.3 REST API

| Method | Path | Purpose | Success response |
|---|---|---|---|
| GET | `/health` | Liveness check | `{"status":"ok"}` (plus `environment` outside production) |
| POST | `/api/measurements` | Create a measurement | `201` with `{"measurement": {...}}` |
| GET | `/api/measurements` | List measurements, newest first (`limit` max 100, `offset`) | `{"rows": [...]}` |
| GET | `/api/measurements/trends` | Daily average BMI (`days`, default 30, max 365) | `{"rows": [{"day", "avg_bmi"}]}` |

Request body for `POST /api/measurements`:

| Field | Type | Allowed values |
|---|---|---|
| `weightKg` | number | Greater than 20 and less than 500 (database constraint) |
| `heightCm` | number | Greater than 0 and less than 300 |
| `age` | number | Greater than 0 and less than 150 |
| `sex` | string | `male` or `female` |
| `activity` | string | `sedentary`, `light`, `moderate`, `active`, `very_active` |
| `measurementDate` | string, optional | `YYYY-MM-DD`; defaults to today |

Invalid input returns `400` with an `error` message. Unexpected failures return `500` with a generic message.

### 3.4 Calculations

- **BMI** = weight (kg) / height (m)², rounded to one decimal place.
- **BMI category:** below 18.5 is `Underweight`, below 25 is `Normal`, below 30 is `Overweight`, otherwise `Obese`.
- **BMR (Mifflin-St Jeor):**
  - Male: `10 × weight + 6.25 × height − 5 × age + 5`
  - Female: `10 × weight + 6.25 × height − 5 × age − 161`
- **Daily calories** = BMR × activity multiplier.

| Activity level | Multiplier |
|---|---|
| `sedentary` | 1.2 |
| `light` | 1.375 |
| `moderate` | 1.55 |
| `active` | 1.725 |
| `very_active` | 1.9 |

### 3.5 Database schema

Defined in [001_create_measurements.sql](app/database/migrations/001_create_measurements.sql). Table `measurements`:

| Column | Type | Notes |
|---|---|---|
| `id` | `SERIAL` | Primary key |
| `weight_kg` | `NUMERIC(5,2)` | Check: greater than 20, less than 500 |
| `height_cm` | `NUMERIC(5,2)` | Check: greater than 0, less than 300 |
| `age` | `INTEGER` | Check: greater than 0, less than 150 |
| `sex` | `VARCHAR(10)` | `male` or `female` |
| `activity_level` | `VARCHAR(30)` | One of the five activity levels |
| `bmi` | `NUMERIC(4,1)` | Calculated |
| `bmi_category` | `VARCHAR(30)` | Calculated |
| `bmr` | `INTEGER` | Calculated |
| `daily_calories` | `INTEGER` | Calculated |
| `measurement_date` | `DATE` | Defaults to the current date |
| `created_at` | `TIMESTAMPTZ` | Defaults to `now()` |

Indexes exist on `measurement_date`, `created_at` and `bmi`.

### 3.6 Backend configuration

The backend reads its settings from environment variables (loaded from `app/backend/.env`).

| Variable | Required | Default | Purpose |
|---|---|---|---|
| `DATABASE_URL` | Yes | none | PostgreSQL connection string. The process exits at startup if it is missing. |
| `PORT` | No | `3000` | API port |
| `NODE_ENV` | No | `development` | In `production`, CORS allows only `FRONTEND_URL` |
| `FRONTEND_URL` | No | `http://localhost` | Allowed browser origin when `NODE_ENV=production` |
| `DB_POOL_SIZE` | No | `20` | Maximum database connections |

---

## 4. Prerequisites

### 4.1 Hardware and accounts

- Laptop or desktop with at least 8 GB RAM, a Core i3 or better, and 256 GB SSD
- Stable internet connection
- Email address for account sign-ups
- Payment card for the AWS account (see [section 5](#5-cloud-account-onboarding-aws))
- A GitHub account

### 4.2 Software

| Tool | Version | Purpose |
|---|---|---|
| Git | Current | Version control |
| Node.js | 22 LTS (18 or newer works) | Backend and frontend toolchain |
| PostgreSQL | 15 or newer | Database |
| Visual Studio Code | Current | IDE |
| ngrok | Current | Public tunnel to the local application |

**Windows (PowerShell)**

```powershell
winget install --id Git.Git -e
winget install --id OpenJS.NodeJS.LTS -e
winget install --id PostgreSQL.PostgreSQL.15 -e
winget install --id Microsoft.VisualStudioCode -e
winget install --id Ngrok.Ngrok -e
```

Close and reopen the terminal afterwards so the new commands are on `PATH`. The PostgreSQL installer asks for a password for the `postgres` superuser; store it in a password manager.

**macOS (Homebrew)**

```bash
brew install git node@22 postgresql@15
brew install --cask visual-studio-code
brew install ngrok
brew services start postgresql@15
```

**Ubuntu / Debian**

```bash
sudo apt-get update
sudo apt-get install -y git postgresql postgresql-contrib curl
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt-get install -y nodejs
```

Install VS Code from the official download page and ngrok from the ngrok download page.

**Verify the installation**

```bash
git --version
node --version
npm --version
psql --version
ngrok version
```

Every command should print a version. If `psql` is not found on Windows, add `C:\Program Files\PostgreSQL\15\bin` to `PATH`.

---

## 5. Cloud Account Onboarding (AWS)

AWS is the cloud used from Module 2 onward. Each learner manages their own account. Nothing in Live Class 1 launches billable resources, but the account and its guardrails are prepared now.

### 5.1 Create the account

1. Open the AWS sign-up page and create an account with an email address and a strong, unique password.
2. Add a payment method and complete identity verification.
3. Choose the Basic (free) support plan.

### 5.2 Secure the root user

The root user has unrestricted access and is used only for account-level tasks.

1. Sign in as the root user and open **Security credentials**.
2. Enable **multi-factor authentication (MFA)** with an authenticator app or a security key.
3. Do **not** create access keys for the root user.

### 5.3 Create an administrative IAM user

Daily work uses an IAM identity, never root.

1. Open **IAM → Users → Create user**.
2. Enable console access and set a strong password.
3. Attach the `AdministratorAccess` policy for the learning environment. Permissions are narrowed in Module 2.
4. Enable MFA for this user.
5. Sign out of root and sign in as the IAM user.

### 5.4 Set a billing guardrail

1. Open **Billing and Cost Management → Budgets → Create budget**.
2. Choose a **monthly cost budget** with a small threshold (for example 5 to 10 USD).
3. Add an email alert at 80% of the budget.

Budgets and billing alarms become mandatory in Module 2. Setting one now prevents surprise charges later.

### 5.5 Choose one region

Select one AWS region, keep it for the whole course, and note it. Mixing regions is a common source of "resource not found" errors.

> Never store AWS access keys in the repository, in prompts, or in screenshots.

---

## 6. Git Repository Onboarding

### 6.1 Configure Git identity

```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
git config --global init.defaultBranch main
```

### 6.2 Authenticate to GitHub with SSH

```bash
ssh-keygen -t ed25519 -C "you@example.com"
```

Accept the default path and set a passphrase. Then add the public key to GitHub (**Settings → SSH and GPG keys → New SSH key**):

```powershell
# Windows PowerShell
Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub
```

```bash
# macOS / Linux
cat ~/.ssh/id_ed25519.pub
```

Test the connection:

```bash
ssh -T git@github.com
```

A message beginning with `Hi <username>!` confirms success. Never share the private key (the file without `.pub`).

### 6.3 Create and clone the repository

1. Create a new repository on GitHub (private is recommended), for example `ai-native-devops`.
2. Clone it and enter the folder:

```bash
git clone git@github.com:<your-username>/ai-native-devops.git
cd ai-native-devops
```

3. Copy the course `app/` folder into the repository so the layout matches [section 3.2](#32-repository-layout).

### 6.4 Add a `.gitignore`

Create `.gitignore` in the repository root before the first commit:

```gitignore
node_modules/
dist/
.env
.env.*
!.env.example
*.pem
*.key
.DS_Store
```

This keeps dependencies, build output and secrets out of Git.

### 6.5 First commit

```bash
git add .gitignore app
git status
git commit -m "chore: add BMI health tracker application"
git push -u origin main
```

Always run `git status` before committing and confirm that no `.env` file is staged.

---

## 7. AI Workspace Setup

Two complementary tools are set up:

| Tool | Where it runs | Typical use |
|---|---|---|
| GitHub Copilot (with Claude models available in the model picker) | Inside VS Code | Explaining code, inline suggestions, chat about the open files, edits across files |
| Claude Code | In the terminal | Multi-step tasks in a repository: reading files, running commands, proposing changes |

The course teaches the workflow (generate, review, verify, gate) rather than a single vendor. The same rules apply to any tool.

### 7.1 GitHub Copilot in VS Code

1. Sign in to GitHub in the browser and confirm that a Copilot plan is active (a free plan or an organization seat both work).
2. In VS Code, install the **GitHub Copilot** and **GitHub Copilot Chat** extensions.
3. Choose **Sign in** when prompted and authorize VS Code.
4. Open the Chat view and use the model picker to select a model. Claude models appear when the plan and organization policy allow them.
5. Verify with a harmless prompt, with `app/backend/src/calculations.js` open:

```text
Explain what calculateMetrics does in this file. Do not change anything.
```

A correct answer describes BMI, the Mifflin-St Jeor BMR formula and the activity multipliers.

**Optional: GitHub Copilot CLI** (an agent in the terminal)

```bash
npm install -g @github/copilot
copilot
```

Sign in with `/login` on first use.

### 7.2 Claude Code in the terminal

1. Install it (requires Node.js 18 or newer):

```bash
npm install -g @anthropic-ai/claude-code
```

2. Start it inside the repository:

```bash
cd ai-native-devops
claude
```

3. Complete the sign-in flow when prompted (an Anthropic account or a supported plan).
4. Verify with a read-only prompt:

```text
Read app/backend/src/routes.js and list the API endpoints with their HTTP methods. Do not modify any file.
```

### 7.3 Working rules for both tools

- Keep the tool in **ask-before-acting** mode: it should request confirmation before running commands or editing files.
- Start in read-only mode (explain, summarize, review) before allowing edits.
- Open only the files needed. Do not give the tool access to `.env` or key files.
- Read every proposed command and diff. The rules in [section 8](#8-safe-ai-usage-rules) apply to both tools.

### 7.4 First useful tasks

| Task | Example prompt |
|---|---|
| Understand the project | "Summarize the architecture of this repository in five bullet points." |
| Review an endpoint | "Review POST /api/measurements for validation gaps. List issues only; do not edit." |
| Explain a failure | "This is the error from the backend log: `<error text without secrets>`. List likely causes, most likely first." |

Each answer is checked against the code and the actual output before acting on it.

---

## 8. Safe AI Usage Rules

Three rules apply every time AI is used.

| Rule | Meaning |
|---|---|
| 1. Never paste secrets or credentials | No passwords, tokens, keys, `.env` contents, AWS credentials or personal data in any prompt |
| 2. Verify every command | Read it, check it against documentation or `--help`, look for destructive flags, confirm the target, prefer a dry run |
| 3. Review every change before applying | Read the full diff, check for secrets and over-broad permissions, run the app and tests, commit in small steps |

**Why this matters.** AI output is untrusted until reviewed. A confident but wrong command can delete data, open a security group to the internet or leak a credential. The engineer who applies the output is accountable for it.

### 8.1 Examples

| Unsafe | Safe |
|---|---|
| Pasting the full `.env` into chat | Pasting the variable names and replacing values with `<PASSWORD>` |
| Running a suggested `rm -rf` or `DROP TABLE` as is | Reading it, confirming the path or object, running it on a copy first |
| Accepting a 300-line change without reading it | Asking for a smaller change and reading the diff |
| Granting `AdministratorAccess` because AI suggested it | Asking for the minimum permissions and checking them against AWS documentation |

### 8.2 Commit a personal rules file

A ready-to-adapt template is provided in [AI-USAGE-RULES.md](AI-USAGE-RULES.md).

1. Copy it into the repository root.
2. Edit it so it reflects personal tools and habits.
3. Commit it:

```bash
git add AI-USAGE-RULES.md
git commit -m "docs: add personal AI usage rules"
git push
```

Committing this file is part of the Live Class 1 goal.

---

## 9. Run the Application Locally

Run order: database, then backend, then frontend. Use three terminal windows: one for each tier, plus one for commands.

### 9.1 Set up the database

**Step 1. Open an administrative `psql` session**

| OS | Command |
|---|---|
| Windows | `psql -U postgres -h localhost` (enter the installer password) |
| macOS (Homebrew) | `psql postgres` |
| Linux | `sudo -u postgres psql` |

**Step 2. Create the role and database**

```sql
CREATE ROLE bmi_user WITH LOGIN PASSWORD '<choose-a-strong-password>';
CREATE DATABASE bmi_health OWNER bmi_user;
\q
```

Use a password without special characters to keep the connection string simple. If special characters are required, URL-encode them in `DATABASE_URL`.

**Step 3. Apply the migration** (from the repository root)

```bash
psql -U bmi_user -h localhost -d bmi_health -f app/database/migrations/001_create_measurements.sql
```

The last line of output reads `Migration 001 completed successfully - measurements table created`.

**Step 4. Verify**

```bash
psql -U bmi_user -h localhost -d bmi_health -c "\dt"
```

The `measurements` table should be listed.

**Alternative: PostgreSQL in Docker** (when Docker is installed and a native install is not wanted)

```bash
# macOS / Linux
docker run --name bmi-db -e POSTGRES_USER=bmi_user -e POSTGRES_PASSWORD=<choose-a-strong-password> -e POSTGRES_DB=bmi_health -p 5432:5432 -v "$(pwd)/app/database/migrations:/docker-entrypoint-initdb.d:ro" -d postgres:15
```

```powershell
# Windows PowerShell
docker run --name bmi-db -e POSTGRES_USER=bmi_user -e POSTGRES_PASSWORD=<choose-a-strong-password> -e POSTGRES_DB=bmi_health -p 5432:5432 -v "${PWD}/app/database/migrations:/docker-entrypoint-initdb.d:ro" -d postgres:15
```

The migration runs automatically on the first start. Docker is introduced formally in Module 10.

### 9.2 Start the backend

```bash
cd app/backend
npm install
```

Create `app/backend/.env` from the template and edit the values:

```bash
# macOS / Linux
cp .env.example .env
```

```powershell
# Windows PowerShell
Copy-Item .env.example .env
```

Use these values for local development:

```dotenv
PORT=3000
NODE_ENV=development
DATABASE_URL=postgresql://bmi_user:<your-password>@localhost:5432/bmi_health
FRONTEND_URL=http://localhost:5173
```

> The template ships with `NODE_ENV=production`, which restricts CORS to `FRONTEND_URL`. Local development uses `development`.
> The template also names the database `bmidb`. The database created in this guide is `bmi_health`, so `DATABASE_URL` must match it.

Start the server:

```bash
npm run dev
```

Expected log output:

```text
Server running on port 3000
Environment: development
API: http://localhost:3000/api
[OK] Database connected at: <timestamp>
```

If the database is unreachable the server stays up and logs `[WARN] Database connection failed at startup`.

**Verify the backend** (in a separate terminal)

```bash
curl http://localhost:3000/health
```

Expected: `{"status":"ok","environment":"development"}`

Create a measurement:

```bash
curl -X POST http://localhost:3000/api/measurements \
  -H "Content-Type: application/json" \
  -d '{"weightKg":70,"heightCm":175,"age":30,"sex":"male","activity":"moderate"}'
```

```powershell
# Windows PowerShell
Invoke-RestMethod -Method Post -Uri http://localhost:3000/api/measurements `
  -ContentType "application/json" `
  -Body '{"weightKg":70,"heightCm":175,"age":30,"sex":"male","activity":"moderate"}'
```

Expected values in the response for this input:

| Field | Value |
|---|---|
| `bmi` | `22.9` |
| `bmi_category` | `Normal` |
| `bmr` | `1649` |
| `daily_calories` | `2556` |

List measurements and trends:

```bash
curl http://localhost:3000/api/measurements
curl "http://localhost:3000/api/measurements/trends?days=30"
```

### 9.3 Start the frontend

In a new terminal:

```bash
cd app/frontend
npm install
npm run dev
```

Open `http://localhost:5173`.

### 9.4 End-to-end verification

1. The dashboard loads without an error banner.
2. Submit a measurement through the form.
3. The new entry appears at the top of the history, with its BMI category.
4. The trend chart updates.
5. Confirm the row exists in the database:

```bash
psql -U bmi_user -h localhost -d bmi_health -c "SELECT id, weight_kg, bmi, bmi_category, measurement_date FROM measurements ORDER BY id DESC LIMIT 5;"
```

### 9.5 Stop everything

Press `Ctrl+C` in the backend and frontend terminals. Stop the database service or Docker container if it is no longer needed (`docker stop bmi-db`).

---

## 10. Expose the Application with ngrok

ngrok creates a temporary public HTTPS URL that forwards to a service on the local machine. It makes the locally running application reachable from another device without deploying it. From Module 2 onward a real deployment on AWS replaces it.

### 10.1 How it fits the architecture

```mermaid
flowchart LR
    P["Any browser on the internet"] -->|"https://random-name.ngrok-free.app"| N["ngrok cloud"]
    N -->|"secure tunnel"| L["ngrok agent on the local machine"]
    L -->|"http://localhost:5173"| F["Vite dev server"]
    F -->|"/api proxy"| A["Express :3000"]
    A --> D["PostgreSQL :5432"]
```

The tunnel points at the **frontend** (port 5173). The Vite proxy forwards `/api` calls to the backend, so the browser stays on a single origin and no CORS change is needed. The backend and database remain private.

### 10.2 One-time setup

1. Create a free account on the ngrok website.
2. Copy the authtoken from the ngrok dashboard.
3. Register it on the machine:

```bash
ngrok config add-authtoken <YOUR_NGROK_AUTHTOKEN>
```

The authtoken is a secret. Do not commit it, paste it into a prompt or share it in a screenshot.

### 10.3 Allow the ngrok host in Vite

Vite 5 rejects requests whose `Host` header is not on an allow list, which shows the error `Blocked request. This host is not allowed.` Add the ngrok domains to `server.allowedHosts` in [vite.config.js](app/frontend/vite.config.js):

```js
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  server: {
    port: 5173,
    allowedHosts: ['.ngrok-free.app', '.ngrok-free.dev'],
    proxy: {
      '/api': {
        target: 'http://localhost:3000',
        changeOrigin: true
      }
    }
  }
});
```

A leading dot allows the domain and every subdomain. Restart `npm run dev` after saving.

### 10.4 Start the tunnel

With the database, backend and frontend running:

```bash
ngrok http 5173
```

ngrok prints a line similar to:

```text
Forwarding   https://<random-name>.ngrok-free.app -> http://localhost:5173
```

Open the `https://` URL in a browser. The free plan may show a one-time warning page; choose **Visit Site**. The ngrok inspection UI is available at `http://127.0.0.1:4040` and lists every request that passed through the tunnel.

### 10.5 Verify

1. Open the public URL from a phone on mobile data, or from another browser profile.
2. Submit a measurement and confirm it appears in the history.
3. Open `http://127.0.0.1:4040` and confirm that `/api/measurements` calls were recorded with status `200` or `201`.

### 10.6 Security notes

- The URL is **public**. Anyone who has it can use the application and add rows to the database. The application has no authentication.
- Share the URL only for the duration of the demo, then stop the tunnel with `Ctrl+C`.
- Never expose the database port (5432) through ngrok.
- Do not put real personal health data in a publicly exposed demo.

---

## 11. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Backend exits with `DATABASE_URL environment variable is not set` | `.env` missing, misnamed or in the wrong folder | Create `app/backend/.env`; confirm the filename has no extension and the variable is spelled exactly |
| `[WARN] Database connection failed at startup` | PostgreSQL not running, wrong host, port or credentials | Start the PostgreSQL service; check `DATABASE_URL`; test with `psql -U bmi_user -h localhost -d bmi_health` |
| `password authentication failed for user "bmi_user"` | Password in `.env` differs from the role's password | Reset it with `ALTER ROLE bmi_user WITH PASSWORD '<new>';` and update `.env` |
| `database "bmidb" does not exist` | `.env` copied from the template without changing the database name | Set `DATABASE_URL` to use `bmi_health` |
| `relation "measurements" does not exist` | Migration not applied | Run the migration from section 9.1, step 3 |
| `500 Failed to create measurement` with a check constraint message in the backend log | Value outside the allowed range (for example weight of 20 or less) | Use values within the ranges in section 3.3 |
| `400 Invalid activity level` | `activity` missing or not one of the five allowed strings | Send one of `sedentary`, `light`, `moderate`, `active`, `very_active` |
| `EADDRINUSE: address already in use :::3000` | Another process uses the port | Stop it, or set a different `PORT` in `.env` and update the Vite proxy target |
| Frontend shows `Failed to load measurements` | Backend not running, or proxy target mismatch | Check `curl http://localhost:3000/health`; confirm the proxy target in `vite.config.js` |
| Browser shows a CORS error | `NODE_ENV=production` with a `FRONTEND_URL` that does not match the browser origin | Use `NODE_ENV=development` locally |
| `Blocked request. This host is not allowed.` | ngrok domain missing from Vite `allowedHosts` | Apply section 10.3 and restart Vite |
| `ERR_NGROK_4018` or authentication error | Authtoken not configured | Run `ngrok config add-authtoken` (section 10.2) |
| ngrok URL loads but the data is empty or errors | Tunnel points at port 3000 instead of 5173 | Restart with `ngrok http 5173` |
| `psql` is not recognized (Windows) | PostgreSQL `bin` folder not on `PATH` | Add `C:\Program Files\PostgreSQL\15\bin` and reopen the terminal |
| `npm` or `node` is not recognized | Terminal opened before installation | Close and reopen the terminal |

When asking an AI tool for help with an error, include the error text and the command that produced it, with passwords and tokens replaced by placeholders.

---

## 12. Completion Checklist

**Cloud and Git**

- [ ] AWS account created, root user protected with MFA
- [ ] Administrative IAM user created with MFA
- [ ] Monthly budget with an email alert configured
- [ ] One AWS region chosen and noted
- [ ] Git identity configured and GitHub SSH connection tested
- [ ] Repository created and cloned, with `.gitignore` committed before any `.env` file existed

**AI workspace**

- [ ] GitHub Copilot signed in and answering in VS Code
- [ ] Claude Code installed and answering in the terminal
- [ ] Both tools verified with read-only prompts
- [ ] `AI-USAGE-RULES.md` customized, committed and pushed

**Application**

- [ ] PostgreSQL role, database and `measurements` table created
- [ ] Backend returns `{"status":"ok"}` from `/health`
- [ ] A measurement created through the API returns the expected BMI, BMR and calories
- [ ] Frontend loads at `http://localhost:5173` and can save a measurement
- [ ] Public ngrok URL opens the application and saves a measurement
- [ ] Tunnel stopped after the check

**Deliverables for this class**

1. The application running locally and over ngrok.
2. A committed personal AI usage rules file.

**Assignment:** set up the AI workspace and write a one-page reflection that maps a target role from the 2026 role map (introduced in Live Class 2).

---

## 13. What Comes Next

| Next | Topic |
|---|---|
| Module 1, Live Class 2 | DevOps in 2026: roles, skills and how AI changes the job |
| Module 2 | Linux and AWS fundamentals: EC2, SSH, IAM, Nginx, Route53, HTTPS |
| Module 3 | Git workflows for teams and AI-assisted troubleshooting |
| Module 4 | The three-tier application deployed on AWS, which becomes the project thread for the rest of the course |

The same code run here locally is deployed to EC2 in Module 4, containerized in Module 10 and moved to Kubernetes in Modules 11 to 13.
