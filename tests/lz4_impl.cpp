// lz4_top in software. state names = where it lives in rtl

#include "lz4_impl.h"

#include <algorithm>
#include <cstring>

namespace {

const uint32_t BLOCK_SZ = 1u << 12;
const uint32_t MAX_OFF = (1u << 12) - 1;
const uint32_t HASH_LB = 12;
const uint32_t MIN_MATCH = 4;
const uint32_t LAST_LITS = 5;
const uint32_t MF_LIMIT = 12;

const uint8_t FRAME_HDR[7] = {0x04, 0x22, 0x4D, 0x18, 0x40, 0x40, 0xC0};

uint32_t read32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

uint32_t hash4(uint32_t v) {
    return (v * 2654435761u) >> (32 - HASH_LB);
}

void put_length(std::vector<uint8_t>& out, uint32_t len) {
    while (len >= 255) {
        out.push_back(255);
        len -= 255;
    }
    out.push_back((uint8_t)len);
}

void put32(std::vector<uint8_t>& out, uint32_t v) {
    for (int i = 0; i < 4; i++) out.push_back((uint8_t)(v >> (8 * i)));
}

// last seq has no match
void put_sequence(std::vector<uint8_t>& blk, const uint8_t* lits, uint32_t lit,
                  bool has_match, uint32_t off, uint32_t mlen) {
    uint32_t mcode = has_match ? mlen - MIN_MATCH : 0;
    blk.push_back((uint8_t)(((lit >= 15 ? 15 : lit) << 4) | (mcode >= 15 ? 15 : mcode)));
    if (lit >= 15) put_length(blk, lit - 15);
    blk.insert(blk.end(), lits, lits + lit);
    if (!has_match) return;
    blk.push_back((uint8_t)(off & 0xFF));
    blk.push_back((uint8_t)(off >> 8));
    if (mcode >= 15) put_length(blk, mcode - 15);
}

} // namespace

std::vector<uint8_t> lz4_model_compress(const uint8_t* in, size_t n) {
    static uint16_t table[1u << HASH_LB];
    memset(table, 0, sizeof(table));

    std::vector<uint8_t> out(FRAME_HDR, FRAME_HDR + 7);

    // like POS_W
    uint32_t bs = 0;
    while (bs < n) {
        uint32_t end = (uint32_t)std::min<size_t>(bs + BLOCK_SZ, n);
        std::vector<uint8_t> blk;
        uint32_t ip = bs;
        uint32_t anchor = bs;

        // S_CHECK
        while (ip + MF_LIMIT <= end) {
            // S_SCAN0 / S_SCAN1
            uint32_t h = hash4(read32(in + ip));
            uint16_t off = (uint16_t)((uint16_t)ip - table[h]);
            table[h] = (uint16_t)ip;
            bool cand_ok = off != 0 && off <= MAX_OFF && off <= ip;

            // S_MATCH0 / S_MATCH1
            uint32_t k = 0;
            if (cand_ok) {
                uint32_t cand = ip - off;
                while (ip + k + LAST_LITS < end && in[ip + k] == in[cand + k]) k++;
            }

            // S_MDONE
            if (k < MIN_MATCH) {
                ip++;
                continue;
            }
            put_sequence(blk, in + anchor, ip - anchor, true, off, k);

            // match-end insert
            uint32_t p = ip + k - 2;
            table[hash4(read32(in + p))] = (uint16_t)p;

            ip += k;
            anchor = ip;
        }

        // trailing lits, then S_BLKEND
        put_sequence(blk, in + anchor, end - anchor, false, 0, 0);
        put32(out, (uint32_t)blk.size());
        out.insert(out.end(), blk.begin(), blk.end());
        bs = end;
    }

    put32(out, 0); // end mark
    return out;
}
