# Zigilant

Draws the murderers for the camp murder game, fairly and in secret.

1. The game master logs in at `/admin`, creates a game and gets a six-digit room code.
   The join page with the code and a QR code can be shown to everyone, e.g. on a projector.
2. Players open the site on their phone (or scan the QR code), enter the code and their name.
3. The game master draws the murderers once everyone is in. Some or all of them can be chosen by
   hand; the rest is drawn among the others.
4. Every player can look at their role once, for 30 seconds, on the device they joined with.
   After that it is gone, so nobody can prove they are innocent.

The game master sees who the murderers are and gives them their item. When a murderer is caught,
"New round" keeps everyone in the game, opens it for latecomers and allows a new draw.

Games are deleted, with all names, 12 days after anyone last used them.

People without a phone are added by the game master and get a printed card with a personal
code. After the draw they enter it on any phone ("Enter a code from the game master") to see
their role once; nothing is stored on that phone.

Every phone remembers the games it joined: scanning the QR code again leads back in under the
same name. If a phone forgot (private window, cleared browser data), the game master creates
a one-time code with "Reconnect" next to the name; it brings the player back and logs out
wherever they were before.

The super admin logs in with `ZIGILANT_SUPER_ADMIN_PASSWORD`, may do everything in every game
and adds or removes game masters, who get a generated password each. Every game master may do
everything in the games they create, and invite other game masters to help: those can add and
remove people, open or close joining and see the murderers, but not draw, start a new round,
delete the game or invite anyone. Removing a game master logs them out at once; their games go
to the super admin.

Once everyone is in, joining can be closed, so nobody can add names until the draw.

A game can let murderers see who the other murderers are. Murderers then get a "Show other
murderers" button with their role, and it is up to each of them to press it.

## Running it

```sh
cp .env.example .env    # then set the password in .env
docker compose up -d
```

The server speaks plain HTTP on port 8080; put it behind a reverse proxy (Caddy, nginx,
Traefik) for HTTPS. Wrong passwords and codes are limited to five per minute per client
address, taken from `X-Forwarded-For`. That header must come from the proxy, so the port
must not be reachable from outside; the compose file only opens it on `127.0.0.1`.
The image checks itself every 30 seconds, so `docker ps` shows whether the server answers.

Settings (environment variables, e.g. in `.env`):

| Variable                        | Default           | Meaning                                   |
| ------------------------------- | ----------------- | ----------------------------------------- |
| `ZIGILANT_SUPER_ADMIN_PASSWORD` | required          | the super admin's password                |
| `ZIGILANT_PORT`                 | `8080`            | port to listen on                         |
| `ZIGILANT_DATA`                 | `data/games.json` | where games are saved (`/data` in Docker) |
| `ZIGILANT_WEB`                  | `web`             | folder with the web pages                 |

Games are saved after every change, so a restart loses no games; game masters have to log in
again.

## Development

Needs Zig 0.18 (see `minimum_zig_version` in [build.zig.zon](build.zig.zon)).

```sh
ZIGILANT_SUPER_ADMIN_PASSWORD=test zig build run    # http://localhost:8080
zig build test
```

To run your own build in Docker instead of the published image, add a
`docker-compose.override.yml`:

```yaml
services:
  zigilant:
    build: .
```

`docker compose up -d --build` then builds the image from the source. The Dockerfile fetches
the Zig version from `minimum_zig_version` from the community mirrors and checks its
signature, so the first build takes a few minutes.

## License

[PolyForm Noncommercial 1.0.0](LICENSE)
