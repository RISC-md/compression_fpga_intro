#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

// sw model of lz4_top
std::vector<uint8_t> lz4_model_compress(const uint8_t* in, size_t n);
