#!/usr/bin/env python3
"""Check the latency SEI of the moq-x264 build in an Annex-B H.264 file.

The stream must carry AUDs (x264 --aud / -x264-params aud=1) so access units
can be told apart.

  check-latency-sei.py STREAM.h264             every access unit has one SEI
  check-latency-sei.py STREAM.h264 --absent    no access unit has one

--any-start-code accepts 3-byte start codes before the SEI: needed for streams
remuxed from MP4/MKV (AVCC), where the converter picks the start codes and x264's
4-byte one does not survive.
"""

import argparse
import re
import sys

UUID = b"benchmark-sei-ts"
NAL_SEI = 6
NAL_AUD = 9
NAL_SLICE = 1
NAL_IDR = 5
PAYLOAD_SIZE = 42


def split_nals(data):
    starts = [m.start() for m in re.finditer(b"\x00\x00\x01", data)]
    for i, pos in enumerate(starts):
        long_start_code = pos > 0 and data[pos - 1] == 0
        end = len(data)
        if i + 1 < len(starts):
            end = starts[i + 1] - (1 if data[starts[i + 1] - 1] == 0 else 0)
        yield long_start_code, data[pos + 3:end]


def has_slice(unit):
    return any(nal and nal[0] & 0x1F in (NAL_SLICE, NAL_IDR) for _, nal in unit)


def split_access_units(data):
    """Splits on AUDs; NALs without a slice (e.g. the x264 version SEI some muxers
    put before the first AUD) are not an access unit and are dropped."""
    unit = []
    for long_start_code, nal in split_nals(data):
        if nal and nal[0] & 0x1F == NAL_AUD and unit:
            if has_slice(unit):
                yield unit
            unit = []
        unit.append((long_start_code, nal))
    if has_slice(unit):
        yield unit


def parse_sei(nal):
    if len(nal) < 3 + PAYLOAD_SIZE + 1:
        return None
    if nal[0] & 0x1F != NAL_SEI or nal[1] != 5 or nal[2] != PAYLOAD_SIZE or nal[3:19] != UUID:
        return None
    if nal[3 + PAYLOAD_SIZE] != 0x80:
        return None
    text = nal[19:3 + PAYLOAD_SIZE].decode("ascii")
    return int(text[0:16], 16), int(text[16:24], 16), chr(int(text[24:26], 16))


def latency_sei(unit, any_start_code):
    """Returns (t0_ns, seq, frame_type) or an error string."""
    found = [(i, long_sc, parse_sei(nal)) for i, (long_sc, nal) in enumerate(unit) if parse_sei(nal)]
    if len(found) != 1:
        return f"{len(found)} latency SEIs"
    index, long_start_code, sei = found[0]
    first_slice = next((i for i, (_, nal) in enumerate(unit) if nal and nal[0] & 0x1F in (NAL_SLICE, NAL_IDR)), None)
    if first_slice is None or index > first_slice:
        return "SEI after the first slice"
    if not long_start_code and not any_start_code:
        return "SEI without a 4-byte start code"
    return sei


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("stream")
    parser.add_argument("--absent", action="store_true")
    parser.add_argument("--any-start-code", action="store_true")
    args = parser.parse_args()

    with open(args.stream, "rb") as f:
        units = list(split_access_units(f.read()))
    if not units:
        sys.exit(f"{args.stream}: no access units")

    if args.absent:
        carrying = sum(1 for unit in units if any(parse_sei(nal) for _, nal in unit))
        print(f"{len(units)} access units, {carrying} with latency SEI")
        sys.exit(1 if carrying else 0)

    seis = []
    for n, unit in enumerate(units):
        result = latency_sei(unit, args.any_start_code)
        if isinstance(result, str):
            sys.exit(f"access unit {n}: {result}")
        seis.append(result)

    seqs = [seq for _, seq, _ in seis]
    if seqs != list(range(seqs[0], seqs[0] + len(seqs))):
        sys.exit("frame_seq is not consecutive")
    types = "".join(frame_type for _, _, frame_type in seis)
    print(f"{len(units)} access units, all with latency SEI; seq {seqs[0]}..{seqs[-1]}; types {types[:32]}")


if __name__ == "__main__":
    main()
