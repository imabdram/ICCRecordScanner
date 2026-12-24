# Project Instructions

## Architecture

This repository contains a Vite/Supabase web console and an offline-first Flutter/Supabase mobile app. Web code is in `src/`; mobile code is in `lib/`; SQL migrations and repairs are in `scripts/`; project documentation is in `docs/`.

## Required practices

- Treat database functions, triggers, RLS, and server-side scope checks as authoritative.
- Never edit production data destructively without a reviewed, reversible migration.
- Run migrations in numeric order and document the current final migration.
- Preserve ICCID/IMSI validation and role/outlet/region rules.
- Run `npm run build` for web changes and Flutter tests/analyze for mobile changes.
- Use the installed skills for browser tests, security review, threat modeling, and Vercel deployment checks.
- Update the relevant docs when behavior or architecture changes.
