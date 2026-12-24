#!/usr/bin/env python3
"""Rebuild one Debian payload while preserving every baseline tar record."""

from __future__ import annotations

import argparse
import copy
import hashlib
import io
import json
import lzma
import struct
import sys
import tarfile
import zlib
from dataclasses import dataclass
from pathlib import Path
from typing import Any


AR_MAGIC = b"!<arch>\n"
AR_HEADER_SIZE = 60
PAYLOAD_PATH = "Library/MobileSubstrate/DynamicLibraries/ios-mcp.dylib"


@dataclass(frozen=True)
class ArMember:
    name: str
    header: bytes
    data: bytes


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_ar(path: Path) -> tuple[bytes, list[ArMember]]:
    archive = path.read_bytes()
    if not archive.startswith(AR_MAGIC):
        raise ValueError(f"{path} is not a Debian ar archive")

    members: list[ArMember] = []
    offset = len(AR_MAGIC)
    while offset < len(archive):
        header = archive[offset : offset + AR_HEADER_SIZE]
        if len(header) != AR_HEADER_SIZE or header[-2:] != b"`\n":
            raise ValueError(f"invalid ar header at offset {offset}")
        name = header[:16].decode("ascii").rstrip()
        try:
            size = int(header[48:58].decode("ascii").strip())
        except ValueError as error:
            raise ValueError(f"invalid ar size for {name}") from error
        offset += AR_HEADER_SIZE
        data = archive[offset : offset + size]
        if len(data) != size:
            raise ValueError(f"truncated ar member {name}")
        members.append(ArMember(name=name, header=header, data=data))
        offset += size
        if size % 2:
            if archive[offset : offset + 1] != b"\n":
                raise ValueError(f"missing ar padding for {name}")
            offset += 1
    return archive, members


def build_ar(
    baseline_archive: bytes,
    baseline_members: list[ArMember],
    replacements: dict[str, bytes],
) -> bytes:
    output = bytearray(AR_MAGIC)
    seen: set[str] = set()
    for member in baseline_members:
        data = replacements.get(member.name, member.data)
        if member.name in replacements:
            seen.add(member.name)
        size_field = f"{len(data):<10}".encode("ascii")
        header = member.header[:48] + size_field + member.header[58:]
        output.extend(header)
        output.extend(data)
        if len(data) % 2:
            output.append(ord("\n"))
    missing = set(replacements) - seen
    if missing:
        raise ValueError(f"missing ar members for replacement: {sorted(missing)}")

    # Keep the outer archive mtime while proving every non-size field survived.
    rebuilt = bytes(output)
    _, rebuilt_members = read_ar_bytes(rebuilt)
    if len(rebuilt_members) != len(baseline_members):
        raise ValueError("top-level ar member count changed")
    for before, after in zip(baseline_members, rebuilt_members):
        if before.name != after.name:
            raise ValueError("top-level ar member order changed")
        if before.header[:48] != after.header[:48] or before.header[58:] != after.header[58:]:
            raise ValueError(f"top-level ar metadata changed for {before.name}")
    if not baseline_archive.startswith(AR_MAGIC):
        raise ValueError("baseline ar magic changed")
    return rebuilt


def read_ar_bytes(archive: bytes) -> tuple[bytes, list[ArMember]]:
    if not archive.startswith(AR_MAGIC):
        raise ValueError("not a Debian ar archive")
    members: list[ArMember] = []
    offset = len(AR_MAGIC)
    while offset < len(archive):
        header = archive[offset : offset + AR_HEADER_SIZE]
        if len(header) != AR_HEADER_SIZE or header[-2:] != b"`\n":
            raise ValueError(f"invalid ar header at offset {offset}")
        name = header[:16].decode("ascii").rstrip()
        size = int(header[48:58].decode("ascii").strip())
        offset += AR_HEADER_SIZE
        data = archive[offset : offset + size]
        if len(data) != size:
            raise ValueError(f"truncated ar member {name}")
        members.append(ArMember(name=name, header=header, data=data))
        offset += size
        if size % 2:
            if archive[offset : offset + 1] != b"\n":
                raise ValueError(f"missing ar padding for {name}")
            offset += 1
    return archive, members


def member_by_name(members: list[ArMember], prefix: str) -> ArMember:
    matches = [member for member in members if member.name.startswith(prefix)]
    if len(matches) != 1:
        raise ValueError(f"expected one {prefix} member, found {len(matches)}")
    return matches[0]


def normalize_tar_path(name: str) -> str:
    while name.startswith("./"):
        name = name[2:]
    return name


def tar_records(archive: bytes) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    with tarfile.open(fileobj=io.BytesIO(archive), mode="r:") as source:
        for member in source.getmembers():
            payload = b""
            if member.isreg():
                extracted = source.extractfile(member)
                if extracted is None:
                    raise ValueError(f"regular member has no data: {member.name}")
                payload = extracted.read()
            records.append(
                {
                    "name": member.name,
                    "normalized_name": normalize_tar_path(member.name),
                    "type": member.type.decode("ascii", "backslashreplace"),
                    "mode": member.mode,
                    "uid": member.uid,
                    "gid": member.gid,
                    "uname": member.uname,
                    "gname": member.gname,
                    "mtime": member.mtime,
                    "linkname": member.linkname,
                    "devmajor": member.devmajor,
                    "devminor": member.devminor,
                    "pax_headers": dict(member.pax_headers),
                    "size": member.size,
                    "sha256": sha256(payload) if member.isreg() else None,
                }
            )
    return records


def metadata_without_size(record: dict[str, Any]) -> dict[str, Any]:
    return {key: value for key, value in record.items() if key not in {"size", "sha256"}}


def rewrite_tar(archive: bytes, changes: dict[str, bytes]) -> bytes:
    output = io.BytesIO()
    normalized_changes = {normalize_tar_path(path): data for path, data in changes.items()}
    applied: set[str] = set()

    with tarfile.open(fileobj=io.BytesIO(archive), mode="r:") as source:
        with tarfile.open(fileobj=output, mode="w:", format=tarfile.PAX_FORMAT) as target:
            for member in source.getmembers():
                normalized = normalize_tar_path(member.name)
                rewritten = copy.copy(member)
                payload: bytes | None = None
                if normalized in normalized_changes:
                    payload = normalized_changes[normalized]
                    rewritten.size = len(payload)
                    applied.add(normalized)
                elif member.isreg():
                    extracted = source.extractfile(member)
                    if extracted is None:
                        raise ValueError(f"regular member has no data: {member.name}")
                    payload = extracted.read()
                target.addfile(rewritten, io.BytesIO(payload) if payload is not None else None)

    missing = set(normalized_changes) - applied
    if missing:
        raise ValueError(f"missing tar members for replacement: {sorted(missing)}")
    return output.getvalue()


def gzip_with_baseline_header(tar_archive: bytes, baseline_gzip: bytes) -> bytes:
    header = baseline_gzip[:10]
    if header[:3] != b"\x1f\x8b\x08" or header[3] != 0:
        raise ValueError("baseline control gzip does not have a simple header")
    compressor = zlib.compressobj(level=9, wbits=-15)
    body = compressor.compress(tar_archive) + compressor.flush()
    trailer = struct.pack("<II", zlib.crc32(tar_archive) & 0xFFFFFFFF, len(tar_archive) & 0xFFFFFFFF)
    return header + body + trailer


def control_tar(baseline_control_gzip: bytes, version: str) -> tuple[bytes, bytes]:
    baseline_tar = zlib.decompress(baseline_control_gzip, wbits=31)
    with tarfile.open(fileobj=io.BytesIO(baseline_tar), mode="r:") as source:
        members = [member for member in source.getmembers() if member.isreg()]
        if len(members) != 1 or normalize_tar_path(members[0].name) != "control":
            raise ValueError("baseline control tar must contain one control file")
        extracted = source.extractfile(members[0])
        if extracted is None:
            raise ValueError("baseline control file is unreadable")
        original_control = extracted.read()

    version_lines = [line for line in original_control.splitlines(keepends=True) if line.startswith(b"Version:")]
    if len(version_lines) != 1:
        raise ValueError("baseline control must contain exactly one Version field")
    rewritten_control = original_control.replace(
        version_lines[0],
        f"Version: {version}\n".encode("ascii"),
        1,
    )
    rewritten_tar = rewrite_tar(baseline_tar, {"control": rewritten_control})
    return rewritten_tar, gzip_with_baseline_header(rewritten_tar, baseline_control_gzip)


def extract_tar_file(archive_path: Path, compressed_prefix: str, file_path: str) -> bytes:
    _, members = read_ar(archive_path)
    compressed = member_by_name(members, compressed_prefix).data
    with tarfile.open(fileobj=io.BytesIO(compressed), mode="r:*") as archive:
        wanted = normalize_tar_path(file_path)
        for member in archive.getmembers():
            if member.isreg() and normalize_tar_path(member.name) == wanted:
                extracted = archive.extractfile(member)
                if extracted is None:
                    break
                return extracted.read()
    raise ValueError(f"{file_path} is absent from {archive_path}")


def changed_records(
    baseline: list[dict[str, Any]],
    candidate: list[dict[str, Any]],
) -> tuple[list[str], list[dict[str, Any]]]:
    if len(baseline) != len(candidate):
        raise ValueError("tar member count changed")
    changed: list[str] = []
    metadata_checks: list[dict[str, Any]] = []
    for before, after in zip(baseline, candidate):
        if metadata_without_size(before) != metadata_without_size(after):
            raise ValueError(f"tar metadata changed for {before['name']}")
        content_changed = before["sha256"] != after["sha256"] or before["size"] != after["size"]
        if content_changed:
            changed.append(before["normalized_name"])
        metadata_checks.append(
            {
                "name": before["name"],
                "metadata_equal": True,
                "content_changed": content_changed,
                "baseline_size": before["size"],
                "candidate_size": after["size"],
                "baseline_sha256": before["sha256"],
                "candidate_sha256": after["sha256"],
            }
        )
    return changed, metadata_checks


def verify_candidate(
    baseline_deb: Path,
    candidate_deb: Path,
    expected_changes: set[str],
) -> dict[str, Any]:
    baseline_archive, baseline_members = read_ar(baseline_deb)
    candidate_archive, candidate_members = read_ar(candidate_deb)
    if len(baseline_members) != len(candidate_members):
        raise ValueError("candidate ar member count differs from baseline")
    for before, after in zip(baseline_members, candidate_members):
        if before.name != after.name:
            raise ValueError("candidate ar member order differs from baseline")
        if before.header[:48] != after.header[:48] or before.header[58:] != after.header[58:]:
            raise ValueError(f"candidate ar metadata differs for {before.name}")

    baseline_control = member_by_name(baseline_members, "control.tar").data
    candidate_control = member_by_name(candidate_members, "control.tar").data
    baseline_data = member_by_name(baseline_members, "data.tar").data
    candidate_data = member_by_name(candidate_members, "data.tar").data

    baseline_control_tar = zlib.decompress(baseline_control, wbits=31)
    candidate_control_tar = zlib.decompress(candidate_control, wbits=31)
    baseline_data_tar = lzma.decompress(baseline_data, format=lzma.FORMAT_ALONE)
    candidate_data_tar = lzma.decompress(candidate_data, format=lzma.FORMAT_ALONE)

    control_changed, control_metadata = changed_records(
        tar_records(baseline_control_tar), tar_records(candidate_control_tar)
    )
    data_changed, data_metadata = changed_records(
        tar_records(baseline_data_tar), tar_records(candidate_data_tar)
    )
    observed_changes = set(control_changed) | set(data_changed)
    if observed_changes != expected_changes:
        raise ValueError(
            f"unexpected content changes: expected={sorted(expected_changes)} "
            f"observed={sorted(observed_changes)}"
        )

    root = next(record for record in tar_records(candidate_data_tar) if record["type"] == tarfile.DIRTYPE.decode("ascii"))
    mcp_root = next(record for record in tar_records(candidate_data_tar) if record["normalized_name"] == "usr/bin/mcp-root")
    if mcp_root["mode"] != 0o4755 or mcp_root["uid"] != 501 or mcp_root["gid"] != 20:
        raise ValueError("mcp-root metadata does not match the baseline contract")
    if root["name"] != "." or root["uid"] != 501 or root["gid"] != 20:
        raise ValueError("payload root metadata does not match the baseline contract")

    return {
        "baselineDeb": str(baseline_deb),
        "baselineDEBSHA256": sha256(baseline_archive),
        "candidatePath": str(candidate_deb),
        "candidateSHA256": sha256(candidate_archive),
        "outerArMembers": [
            {
                "name": member.name,
                "size": len(member.data),
                "sha256": sha256(member.data),
                "metadataPreservedFromBaseline": True,
            }
            for member in candidate_members
        ],
        "observedChangedPaths": sorted(observed_changes),
        "controlMetadataChecks": control_metadata,
        "payloadMetadataChecks": data_metadata,
        "mcpRoot": mcp_root,
        "payloadRoot": root,
        "metadataValidation": "PASS",
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline-deb", required=True, type=Path)
    parser.add_argument("--source-deb", required=True, type=Path)
    parser.add_argument("--output-deb", required=True, type=Path)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--version", required=True)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    _, baseline_members = read_ar(args.baseline_deb)
    baseline_control = member_by_name(baseline_members, "control.tar").data
    baseline_data = member_by_name(baseline_members, "data.tar").data

    _, rewritten_control = control_tar(baseline_control, args.version)
    replacement_dylib = extract_tar_file(args.source_deb, "data.tar", PAYLOAD_PATH)
    baseline_data_tar = lzma.decompress(baseline_data, format=lzma.FORMAT_ALONE)
    rewritten_data_tar = rewrite_tar(baseline_data_tar, {PAYLOAD_PATH: replacement_dylib})
    rewritten_data = lzma.compress(rewritten_data_tar, format=lzma.FORMAT_ALONE, preset=9)

    baseline_archive, baseline_members = read_ar(args.baseline_deb)
    replacements = {
        member_by_name(baseline_members, "control.tar").name: rewritten_control,
        member_by_name(baseline_members, "data.tar").name: rewritten_data,
    }
    candidate = build_ar(baseline_archive, baseline_members, replacements)
    args.output_deb.parent.mkdir(parents=True, exist_ok=True)
    args.output_deb.write_bytes(candidate)

    report = verify_candidate(
        args.baseline_deb,
        args.output_deb,
        expected_changes={"control", PAYLOAD_PATH},
    )
    report.update(
        {
            "version": args.version,
            "sourceDEB": str(args.source_deb),
            "sourceDEBSHA256": sha256(args.source_deb.read_bytes()),
            "replacementDylibSHA256": sha256(replacement_dylib),
            "replacementDylibSize": len(replacement_dylib),
            "compression": {
                "control": "gzip baseline header",
                "data": "LZMA alone preset 9",
            },
            "status": "PASS",
        }
    )
    args.manifest.parent.mkdir(parents=True, exist_ok=True)
    args.manifest.write_text(json.dumps(report, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    print(json.dumps({key: report[key] for key in ("status", "candidatePath", "candidateSHA256")}, indent=2))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, TypeError, ValueError, tarfile.TarError, lzma.LZMAError, zlib.error) as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
