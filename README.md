# Ideas Hub

One repo = your whole idea site. Public visitors see a fast static directory; only you can manage it from a hidden admin panel.

## Structure
- `index.html` public landing page (liquid WELCOME intro + project directory)
- `projects.json` the registry the public page reads (the admin panel edits this file)
- `pages/` standalone pages, one `.html` each (e.g. `pages/syllabus.html`)
- `admin.html` hidden control room at `/admin` (no link anywhere)
- `functions/api/[[path]].js` admin API (login + GitHub commits)
- `functions/api/status.js` example backend endpoint at `/api/status`
- `_headers` security and caching headers

## Deploy (once)
1. Push this folder to a GitHub repo.
2. Cloudflare Dashboard > Workers & Pages > Create > Pages > connect the repo. Build command: none. Output directory: `/`.
3. Add your custom domain under the project's Custom domains tab.
4. Settings > Variables and Secrets (Production), add:
   - `ADMIN_PASSWORD` (Secret) your admin password
   - `GH_TOKEN` (Secret) GitHub fine-grained token, only this repo, permission Contents: Read and write
   - `GH_REPO` your-username/your-repo
   - `GH_BRANCH` only if your branch is not `main`
5. Redeploy once so the variables apply.

## Daily use
- Open `/admin` (type `admin` on the laptop home page, or tap the footer text 7 times on a phone).
- Upload an .html file, name it, publish. It lands in `pages/` and appears on the site in ~30-60 s.
- Backend projects: choose Backend, paste the live URL (or `/api/...`).
- Reorder, hide, edit or delete from the same list.

## Security notes
- The password lives only in Cloudflare, never in the repo or the browser.
- Add a Cloudflare rate-limiting rule for `/api/login` (e.g. 5 requests / 10 min) for extra protection.
- Public pages never call a Function, so visitor traffic is served as free static files.
