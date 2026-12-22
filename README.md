#Dear Reader,
#this project is a voting app that runs 5 services on 3 servers. 


Infrastructure

![alt text](image.png)


the Servers:
| Server | Services | Subnet | Why |
|---|---|---|---|
| **web-server** (t3.small) | vote (Python, :80), result (Node.js, :8080) + jump host | public | two small web apps facing the internet; only door into the private machines |
| **worker-server** (t3.medium) | worker (.NET) | private | only calls out, nobody calls it; the .NET build is memory-hungry |
| **data-server** (t3.small) | Redis (:6379), PostgreSQL (:5432) | private | holds data, must stay private |



and here are the services:

### The services

| Service | Tech | Port | Runs on | Role |
|---|---|---|---|---|
| **vote** | Python | 80 | web-server | voting page; puts each vote into Redis |
| **result** | Node.js | 8080 | web-server | live totals page; reads from PostgreSQL |
| **worker** | .NET | — | worker-server | takes votes from Redis, writes them into PostgreSQL |
| **Redis** | — | 6379 | data-server | in-memory queue between vote and worker |
| **PostgreSQL** | — | 5432 | data-server | persistent store for the counted votes |


How to setup
How to create the infrastructure via terraform
How to deploy the Services

