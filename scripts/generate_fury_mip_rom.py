#!/usr/bin/env python3

from pathlib import Path


def mip_tile_offset(width_log2: int, height_log2: int, level: int) -> int:
    mip_count = max(width_log2, height_log2) + 1
    if width_log2 >= 12 or height_log2 >= 12 or level >= 13 or level >= mip_count:
        return (1 << 18) - 1

    offset = 0
    for current_level in range(mip_count - 1, level, -1):
        current_width_log2 = max(width_log2 - current_level, 2)
        current_height_log2 = max(height_log2 - current_level, 2)
        offset += 1 << (current_width_log2 + current_height_log2 - 4)
    return offset


def main() -> None:
    repo_dir = Path(__file__).resolve().parent.parent
    rtl_dir = repo_dir / "rtl"
    low_words = []
    high_words = []

    for width_log2 in range(16):
        for height_log2 in range(16):
            for level in range(16):
                offset = mip_tile_offset(width_log2, height_log2, level)
                low_words.append(f"{offset & 0x1ff:03x}")
                high_words.append(f"{(offset >> 9) & 0x1ff:03x}")

    (rtl_dir / "mygpu_fury_mip_offset_low.mem").write_text(
        "\n".join(low_words) + "\n", encoding="ascii"
    )
    (rtl_dir / "mygpu_fury_mip_offset_high.mem").write_text(
        "\n".join(high_words) + "\n", encoding="ascii"
    )


if __name__ == "__main__":
    main()
