# R4 report text: database, network access and integration

Draft to paste into the matching sections of MCMP117_Project_Submission_Template.docx.
Replace NN and every [TODO]. Screenshots must come from our own VM (`groupNN-srv`).

## Architecture and choices

Docker Compose runs two containers in the Ubuntu Server VM. `app` is the C# application and `db` is PostgreSQL 17. A client on the same network opens `http://VM_IP:8080`, Docker forwards the request to `app`, and `app` queries `db`.

We chose PostgreSQL because the guidelines recommend it, it is lightweight, and it works with C# through the Npgsql package.

## G5: Database

The topic is a fictional digital game store.

| Table | Columns | Rows |
|---|---|---|
| developers | id (PK), name | 10 |
| games | id (PK), name, price, developer_id (FK to developers.id) | 15 |

One developer can have many games. `init.sql` creates the tables and data automatically on the first start. The data is kept in the Docker volume `pgdata`.

Evidence, run in `/opt/project`:

    sudo docker compose exec db psql -U project -d projectdb -c "SELECT * FROM developers;"
    sudo docker compose exec db psql -U project -d projectdb -c "SELECT * FROM games;"

[TODO screenshot]

## G6: Network access

The VM uses a bridged adapter, so it gets its own IP address on the local network. Port 8080 of the VM is forwarded to port 8080 of the `app` container. The database port is not published.

Evidence:

    ip -4 -brief addr show                  # on the VM
    ipconfig                                # on another Windows computer
    curl.exe http://VM_IP:8080/api/report   # on that other computer

[TODO screenshot showing both IP addresses]

## G7: Reboot

Both services use `restart: unless-stopped`, and Docker starts at boot, so the containers come back by themselves.

Evidence, after `sudo reboot`:

    uptime
    cd /opt/project && sudo docker compose ps

[TODO screenshot]

## Problems and solutions

[TODO: write only problems we really had on our VM, and how we solved them.]
