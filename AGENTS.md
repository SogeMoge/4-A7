# 4-A7

## Code map

- `main.py` is the production entry point. The Pycord bot handles legacy YASB links and the `/rules`, `/builders`, `/reinforcements`, and `/thisistheway` commands.
- The message handler sends the YASB URL to RollBetter, enriches the returned XWS squad with MongoDB data, and renders Discord embeds. Preserve per-channel serialization and the original author's confirmation before deleting their message.
- `bot/config.py` owns environment defaults, URL parsing, and Discord text and limits. `bot/xws2pretty.py` contains formatting, faction colors, and emoji mappings.
- `bot/mongo/search.py` reads the `xwing-data2` database. MongoDB holds a rebuildable copy of the static dataset. `bot/mongo/init_db.py` initializes missing collections from the files in the `submodules/xwing-data2` Git submodule when the bot starts.
- `main_old.py` is the legacy implementation. `openapi/api.py` and `openapi/openapi.yaml` describe the experimental FastAPI service, outside the bot's Docker entry point. Its `/reinit_db` route can drop and reimport collections.

## Development and verification

Use Python 3.13, which matches the Docker base image. Run these commands from the repository root in an activated virtual environment.

```bash
python -m pip install -r requirements.txt
python -m pytest -q
```

- `test_main.py` covers game-mode parsing, upgrade costs, Discord confirmation views, and the message handler. It uses pytest, pytest-asyncio, and pytest-mock for external behavior.
- Importing `main.py` opens `xwsbot.log` and triggers a MongoDB ping through `bot/mongo/search.py`. Use a disposable local `MONGODB_URI` before collecting tests. A short `serverSelectionTimeoutMS` keeps offline test collection responsive. Redact connection strings before sharing failure output.
- Local runtime settings come from `.env`. The main application variables are `DISCORD_TOKEN`, `MONGODB_URI`, `RB_ENDPOINT`, and `XWS_DATA_ROOT_DIR`. Use a test Discord token and test database for integration checks.
- Initialize the recorded dataset revision with `git submodule update --init --recursive`. For a dataset refresh, update the submodule and bring up the stack with fresh MongoDB storage so the bot imports the new revision at startup.

## Deployment

- Production uses `deploy/production/docker-compose.yml` and `xwsbot.service`. Maintenance uses `deploy/maintenance/docker-compose.yml` and `xwsbot.maintenance.service`. Check the installed systemd working directory and the actual container configuration for VPS work. The README's old `deploy/db/stack.yml` example is stale.
- Keep each stack's `.env`, database, and logs separate. The Stargate Compose configurations use `XWSBOT_USER=1000:1000` for `sogemoge` and reach MongoDB at `mongo:27017` over the project network. Preserve active and archived `xwsbot.log*` files and confirm the bot can append to its existing log.
- The systemd units pull images, run Compose `down --volumes`, then run `up`. Cleanup before startup gives MongoDB fresh storage even if the previous shutdown was unclean. A container-level restart reuses the current storage. [Docker Compose volume behavior](https://docs.docker.com/reference/cli/docker/compose/down/)
- Each project manages its own `mongo-data` and `mongo-config` named volumes at `/data/db` and `/data/configdb`. Reserve those volumes for rebuildable data and keep logs on their host bind mounts.
- Keep production and maintenance parallel. They use `docker.io/sogemoge/4-a7:latest` and `docker.io/sogemoge/4-a7-maintenance:latest` respectively, plus `mongo` and `mongo-express`. The bot ports are loopback-only on `8081` and `8082`. Mongo Express uses the optional `admin` profile and loopback ports `9081` and `9082`. MongoDB has no published host port.
- Validate Compose edits with `docker compose --profile admin config --quiet` in the relevant project directory. For deployment verification, check MongoDB health, the new project volumes, and successful dataset import. The TCP readiness probe opens `mongo:27017`; an authenticated ping from the bot verifies its database connection. Check that the bot reaches the Discord Gateway and appends to the restored log.
- Check the workflows in `.github/workflows` before triggering CI. Pushes can build images and trigger a remote deployment. Confirm workflow paths against the installed units. The restored production workflow references `deploy/docker-compose.yml`, while the production unit reads `deploy/production/docker-compose.yml`.

## Git and sensitive data

- Preserve unrelated staged and unstaged work. Publish changes from a separate branch through a PR. Direct pushes and branch protection bypasses require explicit approval for that specific operation.
- Keep real service addresses, SSH material, Discord tokens, MongoDB credentials, and deployment logs out of commits, PR text, and public Actions logs. Keep project-specific deployment values in GitHub Actions settings or private server configuration.
