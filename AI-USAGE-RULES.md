# AI Usage Rules

Personal rules for using AI coding assistants and terminal agents in DevOps work.
Copy this file into your own repository, adjust it, and commit it. Review it again at the start of every milestone.

## 1. Never share secrets

Do not paste any of the following into a prompt, chat, issue or screenshot:

- Passwords, API keys, access tokens, private keys, SSH keys
- AWS access keys, session tokens, or the contents of `~/.aws/credentials`
- `.env` files or database connection strings that contain real passwords
- Customer data, personal data, or internal hostnames and IP addresses

If a secret was pasted by mistake: revoke or rotate it immediately, then remove it from any history.

Use placeholders instead:

```text
DATABASE_URL=postgresql://bmi_user:<PASSWORD>@<DB_HOST>:5432/bmi_health
```

## 2. Verify every command before running it

Before running a command suggested by AI:

- [ ] Read it fully. Understand what each flag does.
- [ ] Check it against official documentation or `--help` / `man`.
- [ ] Look for destructive actions: `rm -rf`, `DROP`, `--force`, `terraform destroy`, `kubectl delete`.
- [ ] Confirm the target: correct directory, correct AWS account and region, correct cluster.
- [ ] Prefer a dry run first (`--dry-run`, `terraform plan`, `git diff`).

## 3. Review every change before applying it

Before accepting AI-generated code, configuration or infrastructure:

- [ ] Read the full diff. Do not accept changes that cannot be explained.
- [ ] Check for hardcoded secrets, open security groups (`0.0.0.0/0`), broad IAM permissions and unpinned versions.
- [ ] Run the application, linters and tests.
- [ ] Commit in small steps so any change can be reverted.

## 4. Accountability

- AI output is a draft, not an answer. The engineer who commits it owns it.
- When AI is wrong, record what was wrong and how it was detected.
- Agents run with the least privilege available: read-only by default, sandbox accounts for experiments.

## 5. Tool settings

- Disable training or data sharing on prompts where the tool allows it.
- Keep `.env`, key files and state files out of the agent's working context (for example through ignore settings).
- Require confirmation before the agent runs terminal commands or edits files.
