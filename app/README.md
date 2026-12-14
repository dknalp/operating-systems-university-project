# R3 — C# API Integration Guide

This document describes the requirements for connecting the R3 application to the R4 database and Docker Compose configuration. The project models a fictional digital game store; it does not include a storefront or user interface.

## Application

- ASP.NET Core Minimal API, .NET 10, Npgsql 11.0.0
- Source: `app/Program.cs` and `app/ProjectApp.csproj`
- Multi-stage Dockerfile: `app/Dockerfile`
- Container HTTP port: `8080`

## Database requirements

Use PostgreSQL (version 17 is suggested). Database: `projectdb`; service: `db`; user: `project`.

| Table | Column | SQL type | Constraint |
|---|---|---|---|
| developers | id | INTEGER | PRIMARY KEY |
| developers | name | VARCHAR(100) | NOT NULL |
| games | id | INTEGER | PRIMARY KEY |
| games | name | VARCHAR(100) | NOT NULL |
| games | price | DECIMAL(10,2) | NOT NULL |
| games | developer_id | INTEGER | NOT NULL, REFERENCES developers(id) |

Create the tables and insert at least 10 rows into each table in `db/init.sql`. Insert developers first, then games with valid developer IDs. Game names, prices and developer names may be fictional. The API reads these rows dynamically; no CSV file is needed.

## Docker Compose integration (R4)

- Set the `app` service build context to `./app` and publish `8080:8080`.
- Set the PostgreSQL service name to `db` and place both services on the same Compose network.
- Mount `./db/init.sql` into `/docker-entrypoint-initdb.d/init.sql` (read-only) and use a persistent volume at `/var/lib/postgresql/data`.
- Set `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD` for the database; obtain the password from `DB_PASSWORD` in `.env` and do not commit real credentials.
- Pass the following environment variable to the application (Compose example):

```yaml
ConnectionStrings__Main: "Host=db;Database=projectdb;Username=project;Password=${DB_PASSWORD}"
```

- Use `restart: unless-stopped` for both services. A database health check (e.g. `pg_isready -U project -d projectdb`) with `depends_on: condition: service_healthy` is recommended because the API does not implement startup connection retries. `init.sql` normally runs only when the database volume is first initialized.

## API endpoints

All endpoints use HTTP GET and return JSON.

| Endpoint | Purpose | Expected result |
|---|---|---|
| `/health` | Check the database using `SELECT 1` | HTTP 200 when online; 503 if the DB connection fails |
| `/api/games` | List all games (SELECT) | Game IDs, names, prices and developer IDs |
| `/api/games/{id}` | Filter by ID (parameterized WHERE) | One game; HTTP 404 for a missing ID |
| `/api/report` | JOIN games and developers | Games with developer names |

## Integration tests

From the repository root, once R4's Compose and SQL files are ready:

```bash
docker compose up -d --build
docker compose ps
curl http://localhost:8080/health
curl http://localhost:8080/api/games
curl http://localhost:8080/api/games/1
curl http://localhost:8080/api/report
```

Use an existing game ID if the seed data does not include ID 1. Test a nonexistent ID for HTTP 404. For the final network test, replace `localhost` with the Ubuntu VM's IP address and run the request from another computer on the same network. On Windows PowerShell, use `curl.exe` instead of `curl`.

**Status:** R3 was built and tested locally with a temporary PostgreSQL database. Integration with R4's actual files and full Ubuntu VM testing remain pending.
