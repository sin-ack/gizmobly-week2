# Week 2 challenge

Currently using 64-thread thread pool and blocking reads/writes.

Results on Ryzen 9950x:

```
$ wrk -t16 -c100 --latency http://localhost:8080/
Running 10s test @ http://localhost:8080/
  16 threads and 100 connections
  Thread Stats   Avg      Stdev     Max   +/- Stdev
    Latency   173.28us  135.36us   4.09ms   77.91%
    Req/Sec    12.70k   351.57    13.89k    69.54%
  Latency Distribution
     50%  142.00us
     75%  245.00us
     90%  325.00us
     99%  626.00us
  2040675 requests in 10.10s, 256.89MB read
Requests/sec: 202055.23
Transfer/sec:     25.44MB
$ python benchmark.py
Completed 8192 requests in 1.209 seconds
Successful responses (status 200 and body matched): 8192
```

## Building

If you have Nix: `nix run .`

If you don't have Nix:
- Download Zig 0.15.1 from https://ziglang.org/download/
- Unpack to directory of choice
- Run: `path/to/zig/zig build run -Doptimize=ReleaseFast`
