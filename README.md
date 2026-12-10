# holotheca-query-text

Zig query plugin for text filtering. ABI v1.

## Query

```json
{"op":"filter","text":"abcabc","needle":"abc"}
```

Returns:

```json
{"op":"filter","count":2,"needle":"abc"}
```

This is the first query operator plugin; it proves that a new query method can
be added by dropping a shared library into the plugin directory, without
recompiling the kernel.

## Build

```powershell
zig build-lib src/text.zig --name text -dynamic -O ReleaseSmall
```

## License

Apache-2.0.
