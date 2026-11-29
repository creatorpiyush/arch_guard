# Hybrid layout: Riverpod with Bloc leftovers

A Riverpod app that still has a `bloc/` folder from before the migration:

```text
lib/features/auth/
  domain/user.dart
  data/auth_repository.dart              ← imports bloc/auth_state.dart
  application/auth_service.dart
  bloc/auth_bloc.dart                    ← imports presentation/widgets/error_banner.dart
  bloc/auth_state.dart
  presentation/login_page.dart           ← imports bloc/auth_bloc.dart
  presentation/widgets/error_banner.dart
```

No preset pattern matches `bloc/` outside `presentation/`, so with `preset: riverpod` alone those files would belong to no layer and go unchecked.

## Let `init` write the config

Run from a clone of the repository (`git clone https://github.com/creatorpiyush/arch_guard && cd arch_guard && dart pub get`).

```bash
dart run arch_guard init example/cases/hybrid_layout --dry-run
```

`init` finds the Riverpod layout (`application/` plus a `flutter_riverpod` dependency) and the `bloc/` folder next to it. Blocs hold UI logic, so it adds `bloc/` to the `presentation` layer. The generated [`arch_guard.yaml`](arch_guard.yaml) contains:

```yaml
# Layout: found domain/, data/, presentation/, application/ folders and a Riverpod dependency, plus bloc/ folders.
preset: riverpod

layers:
  presentation:
    patterns: ["lib/**/presentation/**", "lib/**/bloc/**"]
```

```text
First scan: 7 files
  domain        1 file(s)
  data          1 file(s)
  application   1 file(s)
  presentation  4 file(s)
  1 layer violation(s), 0 circular dependency group(s)
```

`cubit/`, `blocs/` and `cubits/` folders are picked up the same way, and so is a `clean_architecture` layout with blocs.

## Check it

```bash
dart run arch_guard example/cases/hybrid_layout
```

```text
[!] LAYER BOUNDARY VIOLATIONS DETECTED (1):
  ❌ Layer Violation: [data] lib/features/auth/data/auth_repository.dart:1 -> [presentation] lib/features/auth/bloc/auth_state.dart
     Rule: `data` may only import `data`, `domain`.
```

Exit code `1`. The bloc using a widget, and the page using the bloc, are both inside `presentation`, so they're fine. The repository building the old bloc state is not: data never sees the UI. Fix it by returning a domain `User` and letting the bloc build its own state.

If you want blocs checked as a layer of their own, drop `"lib/**/bloc/**"` from `presentation` and add a `bloc` layer under `layers:` (for example `bloc: {patterns: ["lib/**/bloc/**"], allowed_imports: [bloc, application, domain]}`).

Learn more: [Presets](https://creatorpiyush.github.io/arch_guard/presets.html)
