// SPDX-License-Identifier: MIT

// simdutf (Apache-2.0) is used here for benchmark comparison only.
// See https://github.com/simdutf/simdutf

#include <benchmark/benchmark.h>

#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <random>
#include <string>
#include <vector>

#include <simdutf.h>

using Byte = std::uint8_t;

using Fn = bool (*)(const Byte *, Byte *, size_t, size_t, const Byte *);

extern "C" {
bool source_fused(const Byte *, Byte *, size_t, size_t, const Byte *);

bool source_separate(const Byte *, Byte *, size_t, size_t, const Byte *);

const char *backend();
size_t width();

const char *simd_name() { return backend(); }

bool simdutf_valid(const Byte *data, size_t n) {
	return simdutf::validate_utf8(reinterpret_cast<const char *>(data), n);
}

__attribute__((weak)) bool fused(const Byte *in, Byte *out, size_t n,
								 size_t frame, const Byte *keys) {
	return source_fused(in, out, n, frame, keys);
}

__attribute__((weak)) bool separate(const Byte *in, Byte *out, size_t n,
									size_t frame, const Byte *keys) {
	return source_separate(in, out, n, frame, keys);
}
}

extern "C" {
bool basil(const Byte *, size_t);
}

struct Sample {
	size_t n;
	size_t frame;
	size_t off;

	std::vector<Byte> wire;
	std::vector<Byte> out;
	std::vector<Byte> keys;

	Sample(const std::string &text, size_t f, size_t slot, bool valid = true)
		: n(text.size()), frame(f), off(1 + (slot * 13) % 64),
		  wire(off + n + 64), out(wire.size()), keys(4 * ((n + f - 1) / f)) {

		std::mt19937 rng(1234 + slot);

		for (auto &x : keys)
			x = Byte(rng());

		for (size_t i = 0; i < n; ++i) {
			wire[off + i] = Byte(text[i]) ^ keys[4 * (i / f) + (i % f) % 4];
		}

		auto expected = out;

		std::memcpy(expected.data() + off, text.data(), n);

		for (Fn fn : {source_separate, source_fused}) {
			for (size_t i = 0; i < n; ++i)
				out[off + i] = Byte(~text[i]);

			if (run(fn) != valid || (valid && out != expected)) {

				std::cerr << "Verification failed, n=" << n << " frame=" << f
						  << " slot=" << slot
						  << " fused=" << (fn == source_fused) << '\n';

				std::exit(1);
			}
		}
	}

	bool run(Fn fn) {
		return fn(wire.data() + off, out.data() + off, n, frame, keys.data());
	}
};

void add(std::string name, const std::string &text, size_t frame) {
	auto pool = std::make_shared<std::vector<Sample>>();

	for (size_t j = 0; j < 8; ++j)
		pool->emplace_back(text, frame, j);

	name += "/" + std::to_string(text.size()) + "/" + std::to_string(frame);

	for (Fn fn : {source_separate, source_fused}) {
		auto label = name + (fn == source_fused ? "/fused" : "/separate");

		benchmark::RegisterBenchmark(label.c_str(), [=](benchmark::State &s) {
			size_t i = 0;

			for (auto _ : s) {
				if (!(*pool)[i++ & 7].run(fn))
					std::abort();

				benchmark::ClobberMemory();
			}

			s.SetBytesProcessed(s.iterations() * (*pool)[0].n);
		})->UseRealTime();
	}
}

int main(int argc, char **argv) {
	benchmark::Initialize(&argc, argv);

	const auto &impl = simdutf::get_active_implementation();
	benchmark::AddCustomContext("simdutf_implementation",
								std::string(impl->name()));
	benchmark::AddCustomContext("simdutf_description",
								std::string(impl->description()));

	if (benchmark::ReportUnrecognizedArguments(argc, argv))
		return 1;

	benchmark::AddCustomContext("basil_backend", backend());

	benchmark::AddCustomContext("basil_width", std::to_string(width()));

	for (size_t f : {1, 2, 3, 4, 31, 63, 125, 4096}) {
		std::string p(f - 1, 'a');

		Sample(p + u8"🌍", f, 0);

		Sample(p + "\xF0\x9F", f, 0, false);

		Sample(p + "\xED\xA0\x80", f, 0, false);

		Sample(p + "\xC0\x80", f, 0, false);
	}

	for (size_t n : {32, 125, 4096, 65536, 1048576}) {
		for (bool mixed : {false, true}) {
			std::string unit =
				mixed ? u8"hello مرحبا 世界 🌍\n" : "hello world\n";

			std::string text;

			while (text.size() + unit.size() <= n)
				text += unit;

			text.resize(n, 'a');

			for (size_t f : {size_t(63), size_t(4096), n}) {
				if (f > n)
					continue;

				add(mixed ? "mixed" : "ascii", text, f);

				if (f == n)
					break;
			}
		}
	}

	for (size_t n : {32, 125, 4096, 65536, 1048576}) {
		for (bool mixed : {false, true}) {
			std::string unit =
				mixed ? u8"hello مرحبا 世界 🌍\n" : "hello world\n";

			std::string text;
			while (text.size() + unit.size() <= n)
				text += unit;
			text.resize(n, 'a');

			auto data = std::make_shared<std::string>(text);
			auto label = std::string(mixed ? "mixed" : "ascii") + "/basil/" +
						 std::to_string(n);
			benchmark::RegisterBenchmark(label, [data, n](benchmark::State &s) {
				for (auto _ : s) {
					if (!basil(reinterpret_cast<const Byte *>(data->data()), n))
						std::abort();
					benchmark::ClobberMemory();
				}
				s.SetBytesProcessed(s.iterations() * n);
			})->UseRealTime();
		}
	}

	for (size_t n : {32, 125, 4096, 65536, 1048576}) {
		for (bool mixed : {false, true}) {
			std::string unit =
				mixed ? u8"hello مرحبا 世界 🌍\n" : "hello world\n";

			std::string text;
			while (text.size() + unit.size() <= n)
				text += unit;
			text.resize(n, 'a');

			auto data = std::make_shared<std::string>(text);
			auto label = std::string(mixed ? "mixed" : "ascii") + "/simdutf/" +
						 std::to_string(n);
			benchmark::RegisterBenchmark(label, [data, n](benchmark::State &s) {
				for (auto _ : s) {
					if (!simdutf::validate_utf8(
							reinterpret_cast<const char *>(data->data()), n))
						std::abort();
					benchmark::ClobberMemory();
				}
				s.SetBytesProcessed(s.iterations() * n);
			})->UseRealTime();
		}
	}

	if (auto path = std::getenv("CORPUS")) {
		std::ifstream in(path, std::ios::binary | std::ios::ate);

		const auto n = in.tellg();

		if (n <= 0 || n > 8 * 1024 * 1024) {
			std::cerr << "CORPUS must be a readable UTF-8 "
					  << "file of 1 byte to 8 MiB\n";

			return 1;
		}

		std::string text(size_t(n), ' ');

		if (!in.seekg(0).read(text.data(), n))
			return 1;

		add("file", text, 4096);
	}

	if (!benchmark::RunSpecifiedBenchmarks())
		return 1;

	benchmark::Shutdown();
}
