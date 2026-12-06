# SQL over Parquet with Apache DataFusion

[Apache DataFusion](https://datafusion.apache.org/) is a query engine
written in Rust: SQL and data frames over Arrow, Parquet and CSV, run in
parallel. Spatial engines, streaming systems and table formats such as
Delta Lake and Iceberg are built on it. No R package binds it.

It is also large. The wrapper on this page compiles 231 crates in about
twelve minutes, into a 140 MB library. A package that bound DataFusion
in the usual way would carry all of that to every machine that installs
it. With zuffi, the crate is built once, where it is needed, and R
compiles nothing.

On this page a small Rust crate exports a DataFusion session through
[UniFFI](https://mozilla.github.io/uniffi-rs/). Query results cross as
[Arrow
IPC](https://arrow.apache.org/docs/format/Columnar.html#serialization-and-interprocess-communication-ipc)
streams, and [zuarrow](https://pedrobtz.github.io/zuarrow/) reads them
into data frames.

You need Rust (`cargo`),
[uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r), and
zuarrow from [r-universe](https://pedrobtz.r-universe.dev). The code on
this page ran on macOS; the site cannot build the crate, so the output
shown is from that run.

## A session and two tables

The data is one month of New York taxi trips, 3.5 million rows in a
Parquet file, and a CSV of the city’s taxi zones. Both are published by
the [NYC Taxi and Limousine
Commission](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page).

`Session_new()` makes a session: its tables, and the threads its queries
run on. Registering a file reads only its schema.

``` r

library(zuffi)
library(zuarrow)
datafusion <- uniffi_load("target/release/libdatafusion_r.dylib")

s <- datafusion$Session_new()
s$register_parquet("trips", "yellow_tripdata_2025-01.parquet")
#> NULL
s$register_csv("zones", "taxi_zone_lookup.csv")
#> NULL
s$tables()
#> [1] "trips" "zones"
```

## Query

`sql()` runs a query and returns the result as a list of raw vectors,
one IPC stream per batch. `arrow_read()` reads the list as one stream.

``` r

arrow_read(s$sql("SELECT count(*) AS trips FROM trips"))
#>     trips
#> 1 3475226
```

The busiest pickup zones, joining the trips to the zones:

``` r

query <- "
  SELECT z.Borough AS borough, z.Zone AS zone, count(*) AS trips,
         round(avg(t.trip_distance), 1) AS miles,
         round(100 * sum(t.tip_amount) / sum(t.fare_amount), 1) AS tip_pct
  FROM trips t JOIN zones z ON t.PULocationID = z.LocationID
  WHERE t.payment_type = 1 AND t.fare_amount > 0
  GROUP BY z.Borough, z.Zone
  ORDER BY trips DESC
  LIMIT 10"
system.time(top <- arrow_read(s$sql(query)))
#>    user  system elapsed
#>   0.359   0.058   0.105
top
#>      borough                         zone  trips miles tip_pct
#> 1  Manhattan        Upper East Side South 129767   1.7    25.7
#> 2  Manhattan               Midtown Center 128082   2.2    25.0
#> 3  Manhattan        Upper East Side North 122227   1.8    24.8
#> 4     Queens                  JFK Airport 101307  16.5    18.8
#> 5  Manhattan Penn Station/Madison Sq West  92990   2.2    24.2
#> 6  Manhattan                 Midtown East  92713   2.2    25.0
#> 7  Manhattan    Times Sq/Theatre District  89566   2.8    24.3
#> 8  Manhattan          Lincoln Square East  85380   2.1    25.4
#> 9     Queens            LaGuardia Airport  75752   9.7    24.2
#> 10 Manhattan                Midtown North  73276   2.3    24.9
```

A tenth of a second, reading only the five columns the query needs. On
the same machine, duckdb took about as long for the same query.

`explain()` shows how DataFusion runs it: the file is read in parallel,
filtered, joined and aggregated on every core, then merged.

``` r

plan <- strsplit(s$explain(query), "\n")[[1]]
physical <- plan[-seq_len(grep("^physical_plan:", plan))]
cat(sub("Exec.*", "Exec", physical), sep = "\n")
#> SortPreservingMergeExec
#>   SortExec
#>     ProjectionExec
#>       AggregateExec
#>         RepartitionExec
#>           AggregateExec
#>             HashJoinExec
#>               RepartitionExec
#>                 ProjectionExec
#>                   FilterExec
#>                     DataSourceExec
#>               RepartitionExec
#>                 DataSourceExec
```

A whole table comes back too: `arrow_read(s$sql("SELECT * FROM trips"))`
returned 425 batches, 518 MB, as a data frame of 3.5 million rows and 20
columns in 0.4 seconds, timestamps as `POSIXct`.

## Errors are conditions

A failed query is an R condition. Its class names the crate and the
error, and `value$variant` says which kind: `Sql` for a query that does
not parse, `Plan` for an unknown table or column, `Execution` for a
failure while it runs.

``` r

err <- tryCatch(s$sql("SELECT fare FROM trips"), error = function(e) e)
class(err)
#> [1] "datafusion_r_DfError" "uniffi_error"         "zuffi_error"
#> [4] "error"                "condition"
err$value$variant
#> [1] "Plan"
cat(sub("\n.*", "", conditionMessage(err)), "\n")
#> `Session$sql()` failed with DfError.Plan: Schema error: No field named fare.
```

## The crate

A library crate, `datafusion_r`, with DataFusion’s Parquet and SQL
features and a tokio runtime. UniFFI’s version must be the one zuffi
reads, 0.33.

``` toml
[package]
name = "datafusion_r"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib"]

[dependencies]
uniffi = "=0.33.0"
datafusion = { version = "56", default-features = false, features = ["parquet", "sql"] }
tokio = { version = "1.52", features = ["rt-multi-thread"] }

[profile.release]
strip = "debuginfo"
```

`src/lib.rs` exports the `Session` object and the `DfError` error.
DataFusion is asynchronous, and UniFFI’s async calls are not supported
by zuffi, so each method waits for its query on the session’s own
runtime. Results are written as Arrow IPC with arrow-rs’s
`StreamWriter`, one stream per batch, so no single buffer nears UniFFI’s
2 GiB limit.

``` rust
//! Apache DataFusion for R through UniFFI and zuffi: SQL over Parquet and CSV,
//! with results returned as Arrow IPC streams for zuarrow::arrow_read().
use std::fmt::Write as _;
use std::sync::Arc;

use datafusion::arrow::array::{AsArray, RecordBatch};
use datafusion::arrow::datatypes::Schema;
use datafusion::arrow::ipc::writer::StreamWriter;
use datafusion::error::{DataFusionError, Result as DfResult};
use datafusion::prelude::{CsvReadOptions, ParquetReadOptions, SessionConfig, SessionContext};
use tokio::runtime::Runtime;

uniffi::setup_scaffolding!();

/// Why a call failed, by kind. R sees the kind as `err$value$variant`.
#[derive(uniffi::Error, Debug)]
#[uniffi(flat_error)]
pub enum DfError {
    /// The SQL did not parse.
    Sql(String),
    /// The query parsed but cannot be planned: an unknown table or column, a type error.
    Plan(String),
    /// A file could not be found or read.
    Io(String),
    /// The query failed while running.
    Execution(String),
    Other(String),
}

impl std::fmt::Display for DfError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DfError::Sql(m) | DfError::Plan(m) | DfError::Io(m)
            | DfError::Execution(m) | DfError::Other(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for DfError {}

impl From<DataFusionError> for DfError {
    fn from(e: DataFusionError) -> Self {
        let message = e.strip_backtrace();
        // The kind is the innermost error, under any context DataFusion added.
        match e.find_root() {
            DataFusionError::SQL(..) => DfError::Sql(message),
            DataFusionError::Plan(_) | DataFusionError::SchemaError(..) => DfError::Plan(message),
            DataFusionError::IoError(_) | DataFusionError::ObjectStore(_) => DfError::Io(message),
            DataFusionError::Execution(_)
            | DataFusionError::ResourcesExhausted(_)
            | DataFusionError::ArrowError(..)
            | DataFusionError::ParquetError(_) => DfError::Execution(message),
            _ => DfError::Other(message),
        }
    }
}

/// One SQL session: its tables, and the threads its queries run on.
#[derive(uniffi::Object)]
pub struct Session {
    ctx: SessionContext,
    // Each session owns its runtime; dropping the session stops its threads.
    runtime: Runtime,
}

#[uniffi::export]
impl Session {
    #[uniffi::constructor]
    pub fn new() -> Result<Arc<Self>, DfError> {
        let runtime = Runtime::new().map_err(|e| DfError::Other(e.to_string()))?;
        // R names are case-sensitive, so keep SQL identifiers as written:
        // `PULocationID` finds the column without double quotes.
        let config = SessionConfig::new()
            .set_bool("datafusion.sql_parser.enable_ident_normalization", false);
        Ok(Arc::new(Session { ctx: SessionContext::new_with_config(config), runtime }))
    }

    /// Make a Parquet file, or a directory of them, queryable as `name`.
    pub fn register_parquet(&self, name: String, path: String) -> Result<(), DfError> {
        let options = ParquetReadOptions::default();
        Ok(self.runtime.block_on(self.ctx.register_parquet(&name, &path, options))?)
    }

    /// Make a CSV file with a header row queryable as `name`.
    pub fn register_csv(&self, name: String, path: String) -> Result<(), DfError> {
        let options = CsvReadOptions::new();
        Ok(self.runtime.block_on(self.ctx.register_csv(&name, &path, options))?)
    }

    /// The registered tables, sorted.
    pub fn tables(&self) -> Vec<String> {
        let state = self.ctx.state();
        let defaults = &state.config_options().catalog;
        let mut names = (self.ctx.catalog(&defaults.default_catalog))
            .and_then(|c| c.schema(&defaults.default_schema))
            .map(|s| s.table_names())
            .unwrap_or_default();
        names.sort();
        names
    }

    /// Run a query. The result is one Arrow IPC stream per record batch, so
    /// no single buffer nears UniFFI's 2 GiB limit; zuarrow reads the list as
    /// one stream. A result with no batches is one stream holding the schema.
    pub fn sql(&self, query: String) -> Result<Vec<Vec<u8>>, DfError> {
        Ok(self.runtime.block_on(async {
            let df = self.ctx.sql(&query).await?;
            let schema = df.schema().inner().clone();
            let batches = df.collect().await?;
            if batches.is_empty() {
                return Ok(vec![ipc_stream(&schema, &[])?]);
            }
            batches
                .iter()
                .map(|b| ipc_stream(&b.schema(), std::slice::from_ref(b)))
                .collect::<DfResult<Vec<_>>>()
        })?)
    }

    /// The logical and physical plans of a query, as text.
    pub fn explain(&self, query: String) -> Result<String, DfError> {
        let batches = self.runtime.block_on(async {
            self.ctx.sql(&query).await?.explain(false, false)?.collect().await
        })?;
        let mut out = String::new();
        for b in &batches {
            let (kinds, plans) = (b.column(0).as_string::<i32>(), b.column(1).as_string::<i32>());
            for i in 0..b.num_rows() {
                let _ = writeln!(out, "{}:\n{}\n", kinds.value(i), plans.value(i));
            }
        }
        Ok(out.trim_end().to_owned())
    }
}

/// Write batches as one complete Arrow IPC stream.
fn ipc_stream(schema: &Schema, batches: &[RecordBatch]) -> DfResult<Vec<u8>> {
    let mut writer = StreamWriter::try_new(Vec::new(), schema)?;
    for batch in batches {
        writer.write(batch)?;
    }
    Ok(writer.into_inner()?)
}
```

Build it and write the bindings beside the library (`.so` on Linux,
`.dll` on Windows):

``` sh
cargo build --release
uniffi-bindgen-r target/release/libdatafusion_r.dylib
```

## Limits of this approach

- **One copy.** Each batch is written as IPC in Rust and read by
  zuarrow. A handoff with no copy, through Arrow’s C stream interface,
  is planned
  ([zuarrow#261](https://github.com/pedrobtz/zuarrow/issues/261)).
- **No interrupt.** A running query holds R until it ends: Ctrl-C waits
  for it.
- **Threads.** The session’s threads stop when the session is freed. Do
  not
  [`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  the library while a session lives (zuffi refuses while one does), and
  do not fork, as
  [`parallel::mclapply()`](https://rdrr.io/r/parallel/mclapply.html)
  does, after the first query.

## Where next

- [A Rust crate from R:
  regex](https://pedrobtz.github.io/zuffi/articles/rust-regex.md): the
  same steps with a small crate.
- [`?uniffi_load`](https://pedrobtz.github.io/zuffi/reference/uniffi_load.md):
  the Rust types the bindings support.
- `?zuarrow::arrow_read`: reading IPC streams lazily, batch by batch.
- [DataFusion’s SQL
  reference](https://datafusion.apache.org/user-guide/sql/index.html).
