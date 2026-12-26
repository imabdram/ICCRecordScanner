# Project Technology Analysis

## Overview

ICCRecordScanner is a SIM/ICCID inventory and customer-scan system. It manages outlets, regions, sales reps, team leaders, supervisors, stock assignments, requests, returns, reconciliation, and customer scan records.

## Technology stack

- Web: Vite, vanilla JavaScript modules, CSS, Supabase JavaScript client.
- Mobile: Flutter/Dart Android app; `mobile_scanner`, SQLite/sqflite, connectivity sync, Supabase Flutter.
- Backend: Supabase Postgres, SQL functions, triggers, views, RLS, and Supabase Auth.
- Tests: Flutter `flutter_test`; JavaScript validation scripts; Playwright dependency for browser checks.
- Deployment: Vercel for the web app; Android build scripts for the mobile app.

## Architecture

The web UI is under `src/`; data access is centralized in `src/data.js`; views are in `src/views/`. The mobile app is primarily in `lib/main.dart` with local schema/sync support. Database changes are versioned in `scripts/schema_*.sql`.

## Security and permissions

Users are scoped by role, outlet, region, and active status. Database functions and RLS are the authority; the UI must not be treated as a security boundary. ICCIDs are strict 20-digit Luhn values and IMSIs are 15 digits.

## Current challenges

- Long migration history requires strict ordering and a single current source of truth.
- Inventory status, holder, scan, return, and movement history must remain consistent.
- Offline uploads require server-authoritative conflict handling.
- Web and mobile workflows must use the same business rules.

## Missing capabilities

- Automated end-to-end tests for request approval, reconciliation, return/damage handling, and offline conflicts.
- A migration ledger/checksum process.
- A staging database and deployment smoke tests.
