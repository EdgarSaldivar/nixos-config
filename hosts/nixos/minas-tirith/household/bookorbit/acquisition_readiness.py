"""Read-only, aggregate-only BookOrbit acquisition inventory.

This report deliberately never declares acquisition ready. Database row counts
cannot establish that integrations or the request/import path actually work.
"""

import json
import subprocess
import sys


TABLES = (
    "download_clients",
    "request_indexers",
    "request_indexer_managers",
    "book_requests",
    "book_request_downloads",
    "library_folders",
)

# A single read-only, repeatable-read transaction gives the six counts one
# consistent snapshot. Only fixed table names and aggregate values leave psql.
QUERY = """BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY;
SELECT 'download_clients', count(*) FROM public.download_clients
UNION ALL SELECT 'request_indexers', count(*) FROM public.request_indexers
UNION ALL SELECT 'request_indexer_managers', count(*) FROM public.request_indexer_managers
UNION ALL SELECT 'book_requests', count(*) FROM public.book_requests
UNION ALL SELECT 'book_request_downloads', count(*) FROM public.book_request_downloads
UNION ALL SELECT 'library_folders', count(*) FROM public.library_folders;
COMMIT;
"""

BLOCKERS = (
    {
        "code": "acquisition_egress_not_declared",
        "detail": "The BookOrbit manifest declares no acquisition egress; keep acquisition disabled pending a separately reviewed network policy change.",
    },
    {
        "code": "integrations_unverified",
        "detail": "Counts do not verify download clients, indexers, or managers are configured, enabled, reachable, or authorized.",
    },
    {
        "code": "request_flow_unverified",
        "detail": "Counts do not verify a request can be searched, downloaded, and imported successfully.",
    },
    {
        "code": "library_destination_unverified",
        "detail": "Counts do not verify a library folder is correctly selected, writable, and isolated from the dock.",
    },
)


def parse_counts(output):
    """Accept exactly one nonnegative integer per expected table, no row data."""
    counts = {}
    for line in output.splitlines():
        parts = line.split("\t")
        if len(parts) != 2 or parts[0] not in TABLES or parts[0] in counts:
            raise ValueError("unexpected aggregate output")
        if not parts[1].isascii() or not parts[1].isdecimal():
            raise ValueError("unexpected aggregate output")
        counts[parts[0]] = int(parts[1])
    if set(counts) != set(TABLES):
        raise ValueError("incomplete aggregate output")
    return {table: counts[table] for table in TABLES}


def collect_counts():
    # libpq connection settings come from the caller's environment or service
    # configuration; no DSN or password is accepted as an argument or printed.
    result = subprocess.run(
        ["psql", "-X", "-w", "-q", "-A", "-t", "-F", "\t", "-v", "ON_ERROR_STOP=1"],
        input=QUERY,
        text=True,
        capture_output=True,
        timeout=30,
        check=False,
    )
    if result.returncode != 0:
        raise ValueError("aggregate query failed")
    return parse_counts(result.stdout)


def main():
    try:
        counts = collect_counts()
    except (OSError, subprocess.TimeoutExpired, ValueError):
        # psql stderr can contain connection details, so never relay it.
        print("BookOrbit aggregate report failed; no readiness assessment was made.", file=sys.stderr)
        return 1
    print(json.dumps({
        "readiness": "blocked",
        "counts": counts,
        "blockers": BLOCKERS,
    }, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
