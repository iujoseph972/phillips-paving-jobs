# Phillips Paving Jobs

Job management, dispatch and invoicing for Phillips Paving: clients, jobs, scheduler, field screen for phones, reports, imports from Verizon Connect Work, and backups.

This repository holds **only the app's code**. Customer records live in the company's Supabase database, which only signed-in, approved staff can read (row-level security). Nothing in this repository is private.

## How it is put together
- `index.html` – the whole app (runs in any browser, phone or computer).
- `config.js` – the Supabase project address and its public (anon) key. Never put the service_role key here.
- `setup.sql` – creates the tables, access rules, file storage and change log. Run it once in Supabase → SQL Editor (safe to run again).

## Accounts and access
- The first person to sign up becomes **Admin**.
- Everyone after that signs up on the login page and waits until an Admin approves them in **Settings → Team** as Field, Office or Admin.
- Field: jobs, clients, field screen, photos. Office: also import. Admin: also settings, team, and the only role that can export data (CSV exports and full backups).

## Backups
- In the app: **Import → Download full backup** (one .json file with everything). Do this weekly and keep a copy off the computer.
- Every change also keeps the previous version in the `audit` table in Supabase.
- Supabase Pro ($25/month) adds automatic daily backups and stops the free plan's pause after a week without use.
