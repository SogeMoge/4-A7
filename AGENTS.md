# 4-A7

## Bot behavior

`main.py` is the Pycord entry point used by the Docker image. 4-A7 posts readable X-Wing 2.0 Legacy squad summaries in Discord. Follow `main.py` for current behavior when the README or `main_old.py` differs.

1. `on_message` finds the first matching Legacy YASB squad or preview link in a message. The pattern in `bot/config.py` requires `xwing-legacy.com` and a query starting with `f=`. The handler normalizes HTTP to HTTPS, serializes requests per channel and sends the URL to RollBetter using `RB_ENDPOINT`. Preserve the Discord Message Content intent and the per-channel lock when changing this flow.
2. RollBetter returns a squad in X-Wing Squadron Specification (XWS) format. The handler uses the squad's `name`, `faction`, `points` and `pilots` from that response. It reads the format and point limit from `vendor.yasb.link` with `get_gamemode`, which supports Standard, Wildspace, Epic and Quickbuild. The bid is the limit minus the squad points from XWS.
3. MongoDB supplies pilot and upgrade costs, names, card images, ship stats and faction metadata. `calculate_upgrade_cost` handles a fixed `cost.value` or a `cost.values` lookup by ship size, ship agility or pilot initiative. The embed shows pilot and upgrade costs and the per-pilot total. Squad points in the header come from RollBetter.
4. The handler posts faction-colored embeds in the same channel and splits their descriptions at the limit defined in `bot/config.py`. `bot/xws2pretty.py` maps faction colors and ship and initiative emoji. Missing pilots are skipped, missing ships use placeholder metadata, and missing upgrades retain their XWS ID in the display.
5. After posting the embeds, the bot offers to delete the original message. `ConfirmationView` restricts the controls to the original author and only the affirmative button requests deletion. Declining or timing out keeps the original message.

- `/rules` posts buttons for formats, scenarios, tutorials and points. `/builders` posts buttons for compatible squad builders. `on_ready` registers both persistent views. Preserve their button `custom_id` values so already-posted buttons keep working after a restart.
- `/reinforcements` and `/thisistheway` return random GIFs from `bot/config.py`.
- `openapi/api.py` and `openapi/openapi.yaml` are an experimental FastAPI service outside the bot's Docker entry point. Its `/reinit_db` route calls `reload_collections` and can drop catalog data. Use it only with a disposable database during development.

## xwing-data2-legacy integration

The Git submodule at `submodules/xwing-data2` points to [SogeMoge/xwing-data2-legacy](https://github.com/SogeMoge/xwing-data2-legacy). The superproject records the dataset commit, and `.gitmodules` selects `master` for remote updates. XWS identifiers match records by entity type. Keep the upstream IDs intact when handling display names, variants or translations.

| XWS input from RollBetter | Dataset JSON and MongoDB lookup |
| --- | --- |
| `faction` | `data/factions/factions.json` contains faction objects. `find_faction` queries `factions.xws`. |
| `pilots[].id` | `data/pilots/<faction>/<ship>.json` contains one ship object with a nested `pilots` array. `find_pilot` projects the matching element by `pilots.xws`. `find_ship_by_pilot` uses the same key to return the parent ship and its `xws`, `size` and `stats`. |
| IDs in `pilots[].upgrades` | `data/upgrades/<slot>.json` contains an array of upgrades. `find_upgrade` queries `upgrades.xws` and the renderer uses fields such as `cost` and `sides[0].image`. |

- `data/manifest.json` is an upstream index and records the dataset version. For a concrete schema example, inspect `data/pilots/rebel-alliance/t-65-x-wing.json` and `data/upgrades/talent.json` inside the submodule. The bot importer scans collection directories recursively. It does not read the manifest for versioning or file selection.
- At startup, `main.py` calls `prepare_collections` in `bot/mongo/init_db.py` before connecting to Discord. It inserts JSON objects as documents and JSON array elements as separate documents into the application database `xwing-data2`. It imports actions, conditions, damage decks, factions, pilots, quick builds, stats and upgrades. The live squad renderer queries pilots, upgrades and factions through `bot/mongo/search.py`.
- Both Compose projects mount the server checkout's submodule at `/opt/4-A7/xwing-data2`. Use `XWS_DATA_ROOT_DIR=xwing-data2/data` with the image's `/opt/4-A7` working directory. Running from the repository root outside Docker defaults to `submodules/xwing-data2/data`.
- For reproducible local work, use `git submodule update --init --recursive` to check out the recorded revision. For an intentional dataset refresh, use `git submodule update --init --recursive --remote submodules/xwing-data2`, review the revision with `git diff --submodule=log -- submodules/xwing-data2`, and commit the updated submodule pointer through a PR. Deployment workflows use `--remote`, so check `git -C submodules/xwing-data2 rev-parse HEAD` on the target when diagnosing catalog differences.
- Startup imports only missing collections. A new dataset checkout alone leaves existing data in MongoDB. Restart the appropriate systemd service for a dataset refresh on Stargate. Its Compose startup removes and recreates the project's MongoDB volumes so the bot imports from the mounted revision. To verify an import, check the dataset directory and query known pilot, faction and upgrade IDs in `xwing-data2`. The importer can log success when a source directory is empty.

## Development and verification

Use Python 3.13, which matches the Docker base image. Run these commands from the repository root in an activated virtual environment.

```bash
python -m pip install -r requirements.txt
python -m pytest -q
```

- `test_main.py` covers game-mode parsing, upgrade costs, Discord confirmation views, and the message handler. It uses pytest, pytest-asyncio, and pytest-mock for external behavior.
- Importing `main.py` opens `xwsbot.log` and triggers a MongoDB ping through `bot/mongo/search.py`. Use a disposable local `MONGODB_URI` before collecting tests. A short `serverSelectionTimeoutMS` keeps offline test collection responsive. Redact connection strings before sharing failure output.
- Local runtime settings come from `.env`. The main application variables are `DISCORD_TOKEN`, `MONGODB_URI`, `RB_ENDPOINT`, and `XWS_DATA_ROOT_DIR`. Use a test Discord token and test database for integration checks.
- For catalog or renderer changes, compare a real XWS response with sample JSON from the pinned submodule. Test the RollBetter response and MongoDB lookup separately to identify whether a missing field or ID originates in the squad export or the catalog.

## Deployment

- Production uses `deploy/production/docker-compose.yml` and `xwsbot.service`. Maintenance uses `deploy/maintenance/docker-compose.yml` and `xwsbot.maintenance.service`. Check the installed systemd working directory and the actual container configuration for VPS work. The README's old `deploy/db/stack.yml` example is stale.
- Keep each stack's `.env`, database, and logs separate. Use the bot account's numeric UID and GID in `XWSBOT_USER`. The bots reach MongoDB at `mongo:27017` over their project networks. Preserve active and archived `xwsbot.log*` files and confirm the bot can append to its existing log.
- `deploy/docker-compose-setup.sh` runs as root, prompts for an existing non-root Linux account, and checks its log write access and both projects' resolved Compose users. It validates and installs the systemd units and reloads systemd. Service startup is a separate step.
- The systemd units pull images, run Compose `down --volumes`, then run `up`. Cleanup before startup gives MongoDB fresh storage even if the previous shutdown was unclean. A container-level restart reuses the current storage. [Docker Compose volume behavior](https://docs.docker.com/reference/cli/docker/compose/down/)
- Each project manages its own `mongo-data` and `mongo-config` named volumes at `/data/db` and `/data/configdb`. Reserve those volumes for rebuildable data and keep logs on their host bind mounts.
- The production and maintenance Compose files declare `docker.io/sogemoge/4-a7:latest` and `docker.io/sogemoge/4-a7-maintenance:latest` respectively, plus `mongo` and `mongo-express`. The bot ports are loopback-only on `8081` and `8082`. Mongo Express uses the optional `admin` profile and loopback ports `9081` and `9082`. MongoDB has no published host port.
- Validate Compose edits with `docker compose --profile admin config --quiet` in the relevant project directory. For deployment verification, check MongoDB health, the new project volumes, and successful dataset import. The TCP readiness probe opens `mongo:27017`; an authenticated ping from the bot verifies its database connection. Check that the bot reaches the Discord Gateway and appends to the restored log.
- A push to `master` triggers production. The workflow publishes a short-SHA tag and `latest`, updates the server checkout and submodule, then replaces `latest` in the working `deploy/production/docker-compose.yml` with the short SHA from the server checkout before restarting `xwsbot.service`. Expect a local change to that file after the workflow.
- Pushes to other branches can deploy maintenance. The workflow publishes the branch tag and `latest`, updates the checkout and submodule, and restarts `xwsbot.maintenance.service` using the maintenance `latest` image. The manual override workflows also update the submodule and restart their respective services. Check workflow triggers before publishing even documentation changes.

## Git and sensitive data

- Preserve unrelated staged and unstaged work. Keep the user's checkout on its current branch unless they request a switch. Publish changes from a separate branch through a PR. Direct pushes to the default branch and branch protection bypasses require explicit approval for that specific operation.
- Keep real service addresses, SSH material, Discord tokens, MongoDB credentials, and deployment logs out of commits, PR text, and public Actions logs. Keep project-specific deployment values in GitHub Actions settings or private server configuration.
