# cooking

A [Hermes Agent](https://hermes-agent.nousresearch.com) profile distribution: a
kitchen assistant that ingests recipes, plans cooking cycles, answers "what's
for dinner", and writes a shopping handoff into the active plan. It carries no
personal data. Method lives in the skills; facts live in a markdown knowledge
base (KB) reached over an MCP server.

| Skill | Slash command | Source |
|---|---|---|
| `add-recipe` | `/add-recipe` | generated |
| `meal-plan` | `/meal-plan` | generated |
| `whats-for-dinner` | `/whats-for-dinner` | generated |
| `cart-handoff` | `/cart-handoff` | hand-written |

Workflow: `meal-plan` -> `add-recipe` (only if the plan wants a new dish) ->
`cart-handoff`. A planning session ends with the saved plan carrying its
`## Cart handoff` section; the cart is then built in a separate step, outside
this profile.

## Relationship to `plugins-claude/meal-planning`

The Claude Code plugin `plugins-claude/meal-planning` is the source of truth for
`add-recipe`, `meal-plan` and `whats-for-dinner`. This profile's copies under
`skills/` are **generated** by `utils/port-hermes-cooking.py`: `when_to_use` is
folded into `description`, the Claude-only frontmatter keys are dropped, slash
references are rewritten (`/meal-planning:add-recipe` becomes `/add-recipe`),
and named overlays remove every store, browser and Instacart instruction. An
overlay whose anchor text vanishes from the source fails the port loudly, so an
edit to the plugin cannot silently break this profile. Edit the Claude source,
never the generated copy.

`grocery-cart` is deliberately **not** ported. `skills/cart-handoff/` replaces
it: the same preflight, mapping join and pantry prompts, with the browser
automation removed and the result written into the plan instead.

## What is deliberately absent

- No browser, terminal, file, code-execution, computer-use or image toolsets
  (see `agent.disabled_toolsets` in `config.yaml`).
- No store access of any kind, no cart building, no orders.
- No `delete_document` or `update_schema` on the KB server: `tools.include`
  lists only `search`, `get_document`, `get_schema`, `changes_since` and
  `write_document`.
- No model or provider. Choose them per deployment.
- No personal facts, retailer names or hostnames. The KB URL and OAuth client id
  come from environment variables.

## Install on a Hermes gateway

The repository root is not a distribution (`distribution.yaml` is at
`plugins-hermes/cooking/`), so a git URL install does not work. Clone the
repository on the gateway host and install from the directory:

```bash
git clone <this repository> /srv/agent-toolkit
hermes profile install /srv/agent-toolkit/plugins-hermes/cooking --alias
```

Then, for the new profile:

1. Set the environment variables in the profile's `.env`
   (`~/.hermes/profiles/cooking/.env`; install writes `.env.EXAMPLE`):
   - `KB_MCP_URL`: streamable HTTP URL of the KB MCP server.
   - `KB_OAUTH_CLIENT_ID`: the pre-registered OAuth client id for it.
   - If the OAuth client only allows a registered loopback redirect, also add
     `redirect_port: <port>` under `mcp_servers.kb.oauth` in the installed
     profile's `config.yaml`. It is deployment-specific, so it is not shipped.
2. Pick a model and provider: `hermes -p cooking model`.
3. Authorize the KB server: `hermes -p cooking mcp login kb`. On a headless
   host, `--flow device` avoids the browser callback if the authorization server
   offers device authorization.
4. Check the toolsets with `/tools list` and the server with `/reload-mcp`.

`trust: untrusted` makes every KB write (`write_document`) ask for approval
before it runs; answer once per tool with Session or Always to stop the
prompts.

### Update

The installed profile records the directory it was installed from. Update the
clone, then update the profile:

```bash
git -C /srv/agent-toolkit pull
hermes profile update cooking
```

`SOUL.md`, `skills/` and `distribution.yaml` are replaced. `config.yaml` is
**kept** on update, so changes to it here reach an installed profile only with
`hermes profile update cooking --force-config`, which also resets any model or
provider chosen locally.

## Regenerating the skills

After editing anything under `plugins-claude/meal-planning/skills/` or
`utils/skill-frontmatter.py`:

```bash
utils/regen-generated.sh           # regenerate every generated tree
utils/regen-generated.sh --check   # exit non-zero on drift, no writes
```

`python3 utils/port-hermes-cooking.py [--check]` runs this stage alone.
Pre-commit and CI both run the check. Only `add-recipe`, `meal-plan` and
`whats-for-dinner` are managed; `skills/cart-handoff/` is ignored by the port.

## Unverified

Checked against the Hermes 0.23.4 source and documentation only. The profile has
not been installed into a live gateway.

- Tool names. Hermes registers MCP tools as `mcp__<server>__<tool>`, so the KB
  tools are `mcp__kb__search` and so on; `SOUL.md` maps the skills' generic KB
  operations to them.
- `${KB_OAUTH_CLIENT_ID}` inside `oauth.client_id`. The loader expands `${VAR}` in
  every string of a server entry, but only `url` and `headers` fail closed on an
  unset variable; an unset client id would be sent literally.
- Whether the KB server marks its read tools `readOnlyHint: true`. If it does
  not, reads prompt for approval under `trust: untrusted` too.
- The toolset names in `disabled_toolsets` come from the Hermes toolset
  reference; toolsets added by plugins are not covered.
- `hermes_requires: ">=0.23.4"` is the version inspected, not a tested minimum.
- `cart-handoff` writes a default `## Cart handoff` section. If the KB's
  contracts document defines a handoff format, the skill follows that instead;
  whether the real contracts define one is not known here.
- Skills refer to each other by slash command (`/add-recipe`). Hermes loads a
  skill by name; the model is expected to load the named skill when a skill says
  to run it.
