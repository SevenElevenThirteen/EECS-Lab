#include "uart.h"
#include "memory_map.h"

#define SAY_HELLO() do {  \
    uart_write_u8('H');     \
    uart_write_u8('e');     \
    uart_write_u8('l');     \
    uart_write_u8('l');     \
    uart_write_u8('o');     \
    uart_write_u8(',');     \
    uart_write_u8(' ');     \
    uart_write_u8('W');     \
    uart_write_u8('o');     \
    uart_write_u8('r');     \
    uart_write_u8('l');     \
    uart_write_u8('d');     \
    uart_write_u8('!');     \
    uart_write_u8('\r');    \
    uart_write_u8('\n');    \
} while (0)

#define NUM_NODES 10
#define NUM_EDGES 18
#define INF 0x3f3f3f3f

static const i32 edge_u[NUM_EDGES] = {
    0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8
};

static const i32 edge_v[NUM_EDGES] = {
    1, 2, 2, 3, 3, 4, 4, 5, 5, 1, 6, 7, 7, 4, 8, 9, 9, 6
};

static const i32 edge_w[NUM_EDGES] = {
    4, 10, 3, 7, 2, 6, 1, 5, 2, 8, 3, 9, 4, -2, 2, 11, 3, 5
};

static const u32 pow10[10] = {
    1000000000u,
    100000000u,
    10000000u,
    1000000u,
    100000u,
    10000u,
    1000u,
    100u,
    10u,
    1u
};

static void uart_write_i32(i32 val) {
    u32 u;
    i32 started = 0;

    if (val < 0) {
        uart_write_u8('-');
        u = 0u - (u32)val;
    } else {
        u = (u32)val;
    }

    for (i32 i = 0; i < 10; ++i) {
        u32 p = pow10[i];
        u8 digit = 0;
        while (u >= p) {
            u -= p;
            ++digit;
        }
        if (digit != 0 || started || i == 9) {
            uart_write_u8((u8)('0' + digit));
            started = 1;
        }
    }
}

static void bellman_ford(i32 src, i32 dist[NUM_NODES]) {
    for (i32 i = 0; i < NUM_NODES; ++i) {
        dist[i] = INF;
    }
    dist[src] = 0;

    for (i32 iter = 0; iter < NUM_NODES - 1; ++iter) {
        i32 updated = 0;
        for (i32 e = 0; e < NUM_EDGES; ++e) {
            i32 u = edge_u[e];
            i32 v = edge_v[e];
            i32 w = edge_w[e];
            if (dist[u] != INF && dist[u] + w < dist[v]) {
                dist[v] = dist[u] + w;
                updated = 1;
            }
        }
        if (!updated) {
            break;
        }
    }

    for (i32 i = 0; i < NUM_NODES; ++i) {
        if (dist[i] == INF) {
            dist[i] = -1;
        }
    }
}

int main() {
    SAY_HELLO();

    i32 dist[NUM_NODES];
    for (i32 src = 0; src < NUM_NODES; ++src) {
        bellman_ford(src, dist);
        for (i32 dst = 0; dst < NUM_NODES; ++dst) {
            uart_write_i32(dist[dst]);
            if (dst + 1 < NUM_NODES)
                uart_write_u8(' ');
        }
        uart_write_u8('\r');
        uart_write_u8('\n');
    }

    while (1) {
        FPGA_LEDS = FPGA_SWITCHES;
    }

    return 0;
}
