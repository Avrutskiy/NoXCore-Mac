#pragma once

#include <cstdint>

// Darwin's uintptr_t and uint64_t are distinct 64-bit types. Pointer keys
// would otherwise be ambiguous between the integer and float overloads in
// view3d_shadows.cpp. Keep the upstream integer mixing function in charge.
namespace noxsdl {
namespace {
void mix(std::uint64_t& h, std::uint64_t value);

inline void mix(std::uint64_t& h, std::uintptr_t key)
{
    mix(h, static_cast<std::uint64_t>(key));
}
} // namespace
} // namespace noxsdl
