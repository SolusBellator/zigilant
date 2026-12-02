# Zigilant

Draws the murderers for the camp murder game, fairly and in secret.

1. The game master opens `/admin`, creates a game and gets a six-digit room code.
2. Players open the site on their phone, enter the code and their name.
3. The game master draws the murderers (or picks them by hand) once everyone is in.
4. Every player can look at their role exactly once, on the device they joined with.
   After that it is gone, so nobody can prove they are innocent.

The game master sees who the murderers are and hands out the coin.

## Running it

```sh
cp .env.example .env    # then set the password in .env
docker compose up -d
```

with the image set in [docker-compose.yml](docker-compose.yml). The server speaks plain HTTP on
port 8080; put it behind a reverse proxy (Caddy, nginx, Traefik) for HTTPS.

Settings (environment variables, e.g. in `.env`):

| Variable            | Default           | Meaning                                   |
| ------------------- | ----------------- | ----------------------------------------- |
| `ZIGILANT_PASSWORD` | none              | needed to create a game, if set           |
| `ZIGILANT_PORT`     | `8080`            | port to listen on                         |
| `ZIGILANT_DATA`     | `data/games.json` | where games are saved (`/data` in Docker) |
| `ZIGILANT_WEB`      | `web`             | folder with the web pages                 |

Games are saved after every change, so a restart loses nothing.

## Development

Needs Zig 0.18 (see `minimum_zig_version` in [build.zig.zon](build.zig.zon)).

```sh
zig build run    # http://localhost:8080
zig build test
```

Bump `.version` in build.zig.zon with every change. A push to `master` with a new version
publishes the Docker image to the GitHub container registry and tags the release.

## License

[PolyForm Noncommercial 1.0.0](LICENSE)
