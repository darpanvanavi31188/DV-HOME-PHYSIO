# DV Home Physio

Home-visit physiotherapy register for Dr. Darpan Vanavi (2 users).

- Daily visit / OFF tracking, session numbers, entry–exit times
- Locums and away-date cover, locum pay and settlement
- Payments, dues, WhatsApp summaries and reminders
- Pain score and treatment notes per visit
- Daily / weekly / monthly reports

Single file: `index.html`. Deploy as a static site (e.g. Vercel).

## Own website with shared data (Supabase)

1. Create a Supabase project `dv-home-physio` (region Mumbai, ap-south-1).
2. Run `supabase.sql` in the project's SQL editor.
3. Put the Project URL and publishable key in `config.js`.
4. Open the site, and both users tap **Create account** once. Only the first 2 accounts get access.

Live app: https://dv-home-physio.darpan-vanavi31188.workers.dev (Cloudflare, deploys on every push to main)
