<!-- LOVABLE:BEGIN -->
> [!IMPORTANT]
> This project is connected to [Lovable](https://lovable.dev). Avoid rewriting
> published git history — force pushing, or rebasing/amending/squashing commits
> that are already pushed — as it rewrites history on Lovable's side and the
> user will likely lose their project history.
>
> Commits you push to the connected branch sync back to Lovable and show up in
> the editor, so keep the branch in a working state.

## What Lovable manages

Rules outside this block are the project's own. Change the pieces below in
Lovable, not by hand. With the [Lovable MCP](https://mcp.lovable.dev)
connected, `send_message` asks Lovable to do it; otherwise ask the user to
use the editor.

- **Database.** Do not add or edit `supabase/migrations/` or `drizzle/`.
  Ask Lovable to change the schema.
- **Generated files.** Do not edit a file whose header says it is automatically
  generated.
- **AI gateway.** Keep model calls on Lovable's gateway, and keep
  `LOVABLE_API_KEY` out of browser code.
- **Connectors.** Lovable provides native connectors. `list_connectors` shows
  which are enabled; `add_connector` only returns the dashboard link. When a
  connector is enabled, calls go through the connector gateway and need
  `LOVABLE_API_KEY`. When Lovable does not provide one, users can bring their
  own key and store it in Secrets.
- **Secrets.** Lovable manages them. Do not put secret values in the repo.
<!-- LOVABLE:END -->

- Roles live in `public.user_roles` (admin/keeper/member); first signup becomes admin via `handle_new_user` trigger. Why: avoid privilege escalation and bootstrap an owner.
- Request approval goes through the `decide_request` SQL function so stock decrement and status change are atomic and staff-only.
- Invitation-code consumption and invited-role assignment are enforced inside the `handle_new_user` trigger, not only in the signup UI. Why: every signup path must require a valid unused code, consume it atomically, and grant only its assigned role.
- The app is installable via manifest-only home-screen support (`public/manifest.webmanifest`), with no service worker. Why: avoid stale caches in previews; add offline only if requested.
- Keep sensitive profile emails and leader phone numbers behind narrow column grants and staff-checked database functions. Why: row-level access alone cannot protect one sensitive field within an otherwise visible row.
- Enforce reservation and purchase self-approval checks in database functions, not only in the interface. Why: clients can call database functions directly.
