"""A small JSON Schema validator, so the contract needs nothing outside
Python's standard library.

It knows only the keywords the hardware contract's schemas use. A schema
with any other keyword is an error, so a schema can't quietly rely on a
check that never runs.
"""

import json
import re
from pathlib import Path

# Keywords that only document the schema.
NOTES = {"$schema", "$id", "$comment", "title", "description", "examples"}
CHECKS = {
    "$defs", "$ref", "type", "properties", "required", "additionalProperties",
    "items", "minItems", "uniqueItems", "enum", "const", "pattern",
    "minLength",
}

TYPES = {
    "object": dict,
    "array": list,
    "string": str,
    "boolean": bool,
    "null": type(None),
}


class SchemaError(Exception):
    """The schema itself uses something this validator doesn't know."""


def load(path) -> object:
    """Load a schema or a catalogue file.

    The files are named .yaml, as the issue asks, but are written in the
    JSON subset of YAML so the standard library can read them.
    """
    path = Path(path)
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        raise ValueError(
            f"{path}: {e}. These files are YAML written in its JSON subset"
            " (double-quoted keys, no comments), so Python's json module can"
            " read them without PyYAML."
        ) from None


def _type_ok(value, name) -> bool:
    if name == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    return isinstance(value, TYPES[name])


def validate(value, schema, root=None, where="$") -> list[str]:
    """Return a list of problems, empty if the value fits the schema."""
    root = schema if root is None else root
    unknown = set(schema) - NOTES - CHECKS
    if unknown:
        raise SchemaError(f"{where}: unsupported schema keywords {sorted(unknown)}")
    errors: list[str] = []

    if "$ref" in schema:
        ref = schema["$ref"]
        if not ref.startswith("#/$defs/"):
            raise SchemaError(f"{where}: only #/$defs/ references are supported")
        target = root.get("$defs", {}).get(ref[len("#/$defs/"):])
        if target is None:
            raise SchemaError(f"{where}: no definition for {ref}")
        errors += validate(value, target, root, where)

    if "type" in schema:
        names = schema["type"] if isinstance(schema["type"], list) else [schema["type"]]
        for n in names:
            if n not in TYPES and n != "integer":
                raise SchemaError(f"{where}: unknown type {n!r}")
        if not any(_type_ok(value, n) for n in names):
            return errors + [f"{where}: expected {' or '.join(names)}, got {json.dumps(value)}"]

    if "const" in schema and value != schema["const"]:
        errors.append(f"{where}: must be {json.dumps(schema['const'])}")
    if "enum" in schema and value not in schema["enum"]:
        errors.append(f"{where}: {json.dumps(value)} is not one of {schema['enum']}")

    if isinstance(value, str):
        if "minLength" in schema and len(value) < schema["minLength"]:
            errors.append(f"{where}: shorter than {schema['minLength']} characters")
        if "pattern" in schema and not re.search(schema["pattern"], value):
            errors.append(f"{where}: {value!r} does not match {schema['pattern']}")

    if isinstance(value, list):
        if "minItems" in schema and len(value) < schema["minItems"]:
            errors.append(f"{where}: needs at least {schema['minItems']} items")
        if schema.get("uniqueItems"):
            seen = [json.dumps(v, sort_keys=True) for v in value]
            if len(seen) != len(set(seen)):
                errors.append(f"{where}: items must be unique")
        if "items" in schema:
            for i, item in enumerate(value):
                errors += validate(item, schema["items"], root, f"{where}[{i}]")

    if isinstance(value, dict):
        props = schema.get("properties", {})
        for key in schema.get("required", []):
            if key not in value:
                errors.append(f"{where}: missing required key {key!r}")
        extra = schema.get("additionalProperties", True)
        for key, item in value.items():
            if key in props:
                errors += validate(item, props[key], root, f"{where}.{key}")
            elif extra is False:
                errors.append(f"{where}: unknown key {key!r}")
            elif isinstance(extra, dict):
                errors += validate(item, extra, root, f"{where}.{key}")

    return errors
