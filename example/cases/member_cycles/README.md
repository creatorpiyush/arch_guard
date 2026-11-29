# Workspace member cycles

A [Dart workspace](https://dart.dev/tools/pub/workspaces) whose two members depend on each other, with no file-level cycle:

```text
packages/cart       cart.dart     → checkout/price.dart
packages/checkout   checkout.dart → cart/cart_item.dart
```

No file imports a file that imports it back, so there is no circular dependency between files. But `cart` needs `checkout` and `checkout` needs `cart`: neither can be built, tested or released without the other.

## Try it

Run from a clone of the repository (`git clone https://github.com/creatorpiyush/arch_guard && cd arch_guard && dart pub get`).

```bash
dart run arch_guard example/cases/member_cycles
```

```text
✓ No circular dependencies between files.
[!] WORKSPACE MEMBER CYCLES (1):
  ❌ cart -> checkout -> cart
     [cart] packages/cart/lib/cart.dart:1 -> [checkout] packages/checkout/lib/price.dart
     [checkout] packages/checkout/lib/checkout.dart:1 -> [cart] packages/cart/lib/cart_item.dart
```

Exit code `1`. Each line names one import that keeps the loop alive. Fix it by moving the shared code (`Price` or `CartItem`) into a lower member that both use, then keep the direction with [`workspace_rules`](../workspace_rules/README.md).

Learn more: [Workspace member cycles](https://creatorpiyush.github.io/arch_guard/configuration.html#workspace-member-cycles)
