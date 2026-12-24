# Files in no layer

No layer in [`arch_guard.yaml`](arch_guard.yaml) covers [`helpers/format.dart`](lib/helpers/format.dart), so it is never checked for layer violations. `fail_on_unlayered_files: true` makes that fail the run instead of printing a warning.

[`main.dart`](lib/main.dart) has a layer of its own (`app`), so it is not reported.

## Try it

Run from a clone of the repository (`git clone https://github.com/creatorpiyush/arch_guard && cd arch_guard && dart pub get`).

```bash
dart run arch_guard example/cases/unlayered_files
```

```text
[!] FILES IN NO LAYER (1): not checked for layer violations.
  lib/helpers/format.dart

  How to fix: move them into a layer, or add a layer whose `patterns` cover them.
```

Exit code `1`. Without `fail_on_unlayered_files` the file is named in a warning and the run passes.

Already have many such files? Run with `--update-baseline`; later runs fail only on new ones.

Learn more: [Files in no layer](https://creatorpiyush.github.io/arch_guard/configuration.html#files-in-no-layer)
