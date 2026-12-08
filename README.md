# Pgwire

[![Package Version](https://img.shields.io/hexpm/v/pgwire?style=for-the-badge&color=75618E)](https://hex.pm/packages/pgwire)
[![Hex Docs](https://img.shields.io/website?url=https%3A%2F%2Fpgwire.hexdocs.pm%2F&style=for-the-badge&label=hex&up_message=docs&up_color=FF891F&down_message=not%20found&down_color=lightgrey)](https://pgwire.hexdocs.pm/)
[![Tests](https://img.shields.io/github/actions/workflow/status/thehotspur/pgwire/test.yml?branch=main&style=for-the-badge&label=tests)](https://github.com/thehotspur/pgwire/actions/workflows/test.yml)

A typed PostgreSQL client for Pooka: a supervised connection pool, bound
parameters, transactions and savepoints. Errors name the kind of failure
and never carry SQL or values.

## Installation

```sh
pooka add pgwire
```

## Usage

```pooka
module main

import pgwire.{Integer, Text}

main() {
  // A throwaway server for trying this out:
  // docker run -d -e POSTGRES_PASSWORD=pgwire_test -e POSTGRES_DB=pgwire \
  //   -p 127.0.0.1:55434:5432 postgres:17
  let options = pgwire.Options("127.0.0.1", 55434, "postgres", "pgwire_test", "pgwire")
  let assert Ok(pool) = pgwire.start_pool(options, 5)
  let reply = pgwire.query(
    pool,
    "SELECT upper(CAST($1 AS TEXT)), CAST($2 AS BIGINT) * 2",
    [Text("Emma"), Integer(474)]
  )
  pgwire.close(pool)
  let assert Ok(found) = reply
  assert found.rows == [[Text("EMMA"), Integer(948)]]
}
```

## Licence

Licensed under the [Apache License, Version 2.0](LICENSE).
