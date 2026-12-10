# Building an LZ4 Compressor on an FPGA

*Daniel Yi and Varun Sammeta*

As part of the club's first projects, we set out to build a hardware accelerator for something that most ever see in software: data compression. 

Why exactly might this be important? Picture a sensor continuously collecting data and writing to flash memory. Sampling the data is almost never the bottleneck-- instead, we may be limited by how quickly we can store it, how much storage we have available, or how many times we can write to flash before wearing out. 

So why not compress the data directly in hardware before it ever reaches storage? Ideally, such a design would require no external memory, consume relatively little fabric, and produce compressed data that can be decompressed exactly using existing software. 

We ended up building a fully LZ4-compatible compression engine in SystemVerilog that fits on a small FPGA, sustaining an average throughput of 14 MB/s on simulation, and compresses the test corpus to just under half the original size. 

# Why LZ4?

There are plenty of compression algorithms to choose from, but not all of them are easily expressed in hardware. Some leading algorithms include `zstd`, `gzip`, and our favorite `LZ4`. Both `zstd` and `gzip` used advanced tools such as entropy coding, which are not easily expressed in hardware and may require storing substantial memory. On a small FPGA, we'd rather spend these resources elsewhere. 

LZ4 makes a tradeoff by sacrificing some compression efficiency in favor of raw speed and simplicity. Any string of bytes that has been repeated can be represented instead by a length and an offset, so the core idea is to greedily choose only profitable sequences. LZ4 then emits sequences of a token, length information, literals, and matches which are all byte-aligned (unlike entropy coding-type algorithms), so we don't need to do any bitpacking. 

# Implementing in hardware

It would be prohibitively expensive to scan through every single previously encountered byte whenever we want to find a repeated sequence. Instead, we can maintain a hash table that maps four-byte sequences to their last encountered position. Whenever we encounter a new sequence, we hash it, retreieve a candidate position, and check if the bytes actually match. If they do, continue comparing bytes until the end of the match. 

Our implementation uses a single-candidate greedy strategy. That is, we don't search for multiple possible matches or determine if a different match may lead to better future compression, we simply take whichever match we land on. This makes the algorithm very straightforward as a finite state machine. However, turning this into an efficient design introduces some more interesting problems that aren't as apparent in software. 

Below, we outline every component of the system. 

## Ring Buffer

Since we're compressing a continuous stream of data, we can't simply keep everything we've received in memory. Instead, we maintain a fixed-size ring buffer containing our recent input history. As new data arrives, we reuse the space occupied by older data that is no longer needed. This allows us to process arbitrarily long streams with a fixed amount of memory.

In software, we can generally read from an array whenever we want. In hardware, memory accesses are physical operations through ports available on a block of memory. At any given point during match extension, the compressor may need to perform three memory operations: writing incoming data into the buffer, reading the byte at the current position, and reading the byte at the candidate match position.

A conventional dual-port RAM doesn't give us enough independent ports to do all three simultaneously. One solution would be arbitration, but this introduces additional complexity and may reduce throughput. Instead, we simply duplicate the memory so that both copies receive identical writes but have independent read ports, eliminating contention between these accesses at the cost of additional memory.

## Hash Table

Our hash table contains 4096 entries, each storing a position in the input stream. Whenever we encounter a four-byte sequence, we hash it to obtain an index into the table, retrieve the previous position, and replace it with our current position. Hash collisions are handled simply: we simply do a bytewise comparison against the literal bytes in the ring buffer, so collisions may cause missing a match but not incorrect compression. 

## Encoder

The encoder is what ties the ring buffer and hash table together. We implement it as a 15-state finite state machine, which can be roughly broken down into three parts: scanning for matches, extending matches, and emitting compressed sequences.

One limitation of our design is that block RAM is synchronous, so we cannot read and compare two bytes within the same cycle in our current implementation. Instead, match extension takes two cycles per byte-- one to issue both memory reads, and one to compare the resulting bytes. Once we've reached the end of a match, we emit the corresponding LZ4 sequence and continue scanning from where the match ended.

## Frame Writer

One distinction we haven't yet made is that between LZ4 blocks and frames. The encoder itself only produces compressed blocks, but for the output to be directly consumable by existing LZ4 software, we need to wrap these blocks in a frame containing some additional metadata.

This introduces a somewhat annoying problem: each block in an LZ4 frame must be preceded by its compressed size, which we obviously don't know until we've finished compressing the block. So instead of directly emitting compressed data, we store it in a FIFO (first-in, first-out queue), alongside a separate FIFO containing the sizes of completed blocks. The frame writer can then emit the size of a block followed by the block itself, independently of the encoder.

# Results

To test the correctness of our implementation, we wrote a corresponding software implementation and compared its output against that of our hardware in simulation. We also decompressed the hardware's output using the existing LZ4 library to verify that we could recover the original data exactly.

We benchmarked our design against the Canterbury corpus (a collection of files commonly used to benchmark compression algorithms), as well as two synthetic datasets more representative of our original use case: sensor readings and binary telemetry data.

Across approximately 4 MB of data, we obtained the following results:

| Implementation | Compressed size (% of original) |
|---|---:|
| Our implementation | **49.39%** |
| LZ4 (4 KiB blocks) | 50.83% |
| LZ4 (unrestricted) | 45.62% |
| LZ4 High Compression | 36.60% |

Interestingly, given the same 4 KiB block and window constraints, we actually compress slightly better than the reference software implementation. Why exactly might this be the case? The software implementation makes use of an optimization where, after repeatedly failing to find matches, it starts skipping positions in the input. Since we don't implement this optimization, we occasionally find matches that the software implementation otherwise skips.

We also wanted to see where exactly our compressor spends most of its time. Since our encoder is a finite state machine, we can simply keep track of which state we're in at every cycle during simulation.

| Operation | % of total cycles |
|---|---:|
| Extending matches | 46.4% |
| Scanning for matches and reloading the window | 36.8% |
| Emitting sequences | 16.7% |
| Framing and draining | 0.1% |

Another interesting observation is that the more compressible the data is, the faster we can compress it. Intuitively, this makes sense-- extending an existing match only takes two cycles per byte, while finding new matches and emitting literals requires considerably more work. In fact, we found that the relationship between compressed size and cycles per byte is almost perfectly linear across our test corpus.

Finally, we synthesized our design and ran place and route targeting a Lattice ECP5-25F FPGA.

| Metric | Result |
|---|---:|
| Maximum clock frequency | 60.7 MHz |
| Average cycles per byte | 4.17 |
| Estimated average throughput | 14.6 MB/s |
| LUT utilization | 7% |
| Flip-flop utilization | 2% |
| Block RAM utilization | 28% |

Depending on the compressibility of the input, our estimated throughput ranges from 11.1 MB/s to 22.6 MB/s, all without requiring any external memory.

# Future Work

There are quite a few things that could be done to improve upon our current implementation. Given that almost half of our cycles are spent extending matches, perhaps the most obvious optimization would be to compare multiple bytes at once rather than doing so byte by byte. We could also experiment with larger compression windows, different hash table configurations, and pipelining parts of the encoder.

For those interested in a more rigorous treatment of the design, as well as the full methodology and benchmark results, we've put together a separate technical writeup which can be found here: [TeX PDF](https://github.com/RISC-md/compression_fpga_intro/blob/daniel/docs/writeup.pdf) · [Source code](https://github.com/RISC-md/compression_fpga_intro/tree/daniel)
