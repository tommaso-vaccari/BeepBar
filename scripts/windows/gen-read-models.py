#!/usr/bin/env python3
"""Generate the Windows C# DTOs from the shared engine's JSON schemas."""

import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMAS = ROOT / "docs/windows/contract"
OUTPUT = ROOT / "windows/app/BeepBar.Core.Interop/Contract/ReadModels.g.cs"


# The readers of the plain types, in ReadModelReader (ContractJson.cs). A model or an enum has one with its own name.
READERS = {"string": "Text", "bool": "Flag", "int": "Int", "ulong": "Unsigned", "long": "Long", "double": "Number", "DateTimeOffset": "Date"}


def pascal_case(name):
    if not re.fullmatch(r"[a-z][A-Za-z0-9]*", name):
        raise ValueError(f"Expected a lower camel case schema identifier, got {name!r}")
    return name[0].upper() + name[1:]


class ModelGenerator:
    def __init__(self, schema_name, schema):
        self.prefix = pascal_case(schema_name)
        self.definitions = schema.get("$defs", {})
        self.declarations = {}
        self.enums = set()
        self.readers = []
        self.add_record(self.prefix + "Model", schema, root=True)
        for key, definition in self.definitions.items():
            self.add_record(self.prefix + pascal_case(key), definition)

    def resolve_type(self, schema, name):
        if "$ref" in schema:
            scope, key = schema["$ref"].rsplit("/", 1)
            if scope != "#/$defs" or key not in self.definitions:
                raise ValueError(f"Unsupported reference {schema['$ref']!r} in {name}")
            return self.prefix + pascal_case(key)

        schema_type = schema["type"]
        nullable = isinstance(schema_type, list)
        if nullable:
            value_types = set(schema_type) - {"null"}
            if len(schema_type) != 2 or len(value_types) != 1:
                raise ValueError(f"Unsupported type union in {name}: {schema_type}")
            schema_type = value_types.pop()

        if schema_type == "object":
            self.add_record(name, schema)
            csharp_type = name
        elif schema_type == "array":
            csharp_type = self.resolve_type(schema["items"], name + "Item") + "[]"
        elif schema_type == "string" and "enum" in schema:
            values = [pascal_case(value) for value in schema["enum"] if value is not None]
            self.add(name, f"public enum {name} {{ {', '.join(values)} }}")
            self.enums.add(name)
            self.readers.append(
                f"    private static {name} {name}(JsonElement json) => Text(json) switch\n    {{\n"
                + "".join(f'        "{value}" => Contract.{name}.{pascal_case(value)},\n' for value in schema["enum"] if value is not None)
                + f'        _ => throw new JsonException("unknown {name} value"),\n    }};'
            )
            csharp_type = name
        elif schema_type == "string" and schema.get("format") == "date-time":
            csharp_type = "DateTimeOffset"
        else:
            csharp_type = {"string": "string", "boolean": "bool", "integer": "long", "number": "double"}[schema_type]

        return csharp_type + ("?" if nullable else "")

    def add(self, name, declaration):
        if name in self.declarations:
            raise ValueError(f"Duplicate declaration {name}")
        self.declarations[name] = declaration

    def add_record(self, name, schema, *, root=False):
        properties = schema["properties"]
        if set(properties) != set(schema["required"]) or schema["additionalProperties"] is not False:
            raise ValueError(f"{name} must have a fixed shape and require every property")
        parameters, arguments = [], []
        for key, value in properties.items():
            member = pascal_case(key)
            if root and key == "schemaVersion":
                csharp_type = "int"
            elif root and key == "generation":
                csharp_type = "ulong"
            else:
                csharp_type = self.resolve_type(value, name.removesuffix("Model") + member)
            parameters.append(f"    {csharp_type} {member}")
            arguments.append("        " + self.read_value(csharp_type, f'json.GetProperty("{key}"u8)', key + "Value"))

        declaration = f"public sealed record {name}(\n" + ",\n".join(parameters) + ")"
        if root:
            declaration += (
                f" : IReadModel\n{{\n    public static int ModelId => Model.{self.prefix};\n"
                f"    static IReadModel IReadModel.Read(JsonElement json) => ReadModelReader.{name}(json);\n}}"
            )
        else:
            declaration += ";"
        self.add(name, declaration)
        self.readers.append(f"    internal static {name} {name}(JsonElement json) => new(\n" + ",\n".join(arguments) + ");")

    @staticmethod
    def read_value(csharp_type, value, local):
        if csharp_type.endswith("?"):
            inner = ModelGenerator.read_value(csharp_type[:-1], local, local)
            return f"{value} is {{ ValueKind: not JsonValueKind.Null }} {local} ? {inner} : null"
        if csharp_type.endswith("[]"):
            return f"Items({value}, {READERS.get(csharp_type[:-2], csharp_type[:-2])})"
        return f"{READERS.get(csharp_type, csharp_type)}({value})"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="fail if the checked-in C# is stale")
    args = parser.parse_args()
    declarations = [
        "// <auto-generated by scripts/windows/gen-read-models.py />",
        "#nullable enable",
        "using System.Text.Json;",
        "namespace BeepBar.Core.Interop.Contract;",
    ]
    readers = []
    for path in sorted(SCHEMAS.glob("*.schema.json")):
        schema = json.loads(path.read_text(encoding="utf-8"))
        name = path.name.removesuffix(".schema.json")
        generated = ModelGenerator(name, schema)
        declarations.extend(generated.declarations.values())
        readers += generated.readers
    declarations.append("internal static partial class ReadModelReader\n{\n" + "\n\n".join(readers) + "\n}")
    source = "\n\n".join(declarations) + "\n"
    if args.check:
        if not OUTPUT.exists() or OUTPUT.read_text(encoding="utf-8") != source:
            parser.exit(1, "Windows read models are stale. Run python scripts/windows/gen-read-models.py.\n")
    else:
        OUTPUT.write_text(source, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
