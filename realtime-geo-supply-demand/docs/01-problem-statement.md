# 1. Problem statement and assumptions

[← Back to README](../README.md) · [Next: Requirements →](02-requirements.md)

## Problem

> A ride-hailing company wants to show riders and drivers how busy each area of a city is, in near real time, and feed the same signal into dynamic pricing.
>
> Design a system that computes **supply and demand per geographic area, continuously, across all cities**, and makes it available to the pricing service and to driver apps.

## Assumptions

The problem leaves several things open. The design below is built on these assumptions; each one should be confirmed with the stakeholders, and the design notes where a different answer would change it.

### Signals

- **Supply** = online drivers. Every online driver app sends a location ping about every 4 seconds with driver ID, latitude/longitude, timestamp and status (`AVAILABLE`, `ON_TRIP`, `OFFLINE`). Status changes also arrive as separate events.
- **Demand** = two signals: riders requesting a **fare quote** (intent) and riders submitting a **ride request**. Both carry rider ID, pickup location and timestamp; ride requests also carry a request ID that is reused on retries.

### Ingestion

- All four event streams already land in **regional Kafka topics** owned by the mobile gateway team, partitioned by driver ID or rider ID (not by location). Ingestion from devices is out of scope.

### Scale (global)

- ~1M drivers online at peak → **~250K pings/s** at peak; average is ~⅓ of peak.
- **~300K fare quotes/s** and **~25K ride requests/s** at peak.
- ~30M trips/day across ~10,000 cities.
- Events are 200–500 bytes.

### Area model

- Areas are **H3 hexagonal cells at resolution 8** (a few hundred metres across). A city has thousands of cells; a few million cells are active globally at peak.
- *If areas were instead fixed administrative zones, the geo-tagging step would change to a point-in-polygon lookup; the rest of the design stays the same.*

### Consumers

- **Pricing service:** reads the latest values for a cell (and its neighbours) on every fare quote, on the rider's request path.
- **Driver apps:** show a demand heatmap through an existing mobile gateway; this system exposes an API to the gateway.
- **Data science and audit:** need history.

### Freshness

- Pricing must not use a signal older than **60 seconds**; target **under 30 seconds** end to end.
- The heatmap tolerates ~1 minute of staleness.
- A per-minute picture that refreshes every 15 seconds is sufficient; sub-second freshness is not required.

### Correctness

- **Approximate is acceptable** (within a few percent). Very late events may be dropped in favour of freshness.
- **No systematic distortion:** a driver must not be counted twice, and drivers on a trip must not count as supply.
- **Auditable:** it must be possible to tell which values were used for a given quote.

### Availability

- Tier 1, **≥ 99.9%**, with each region isolated from the others.
- Pricing never blocks on this system: it uses **last known values for up to 5 minutes**, then falls back to **no surge**.

### Geography

- Cities belong to regions, and each region has its own Kafka clusters. Global analytics happen in the data lake, not on the hot path.
