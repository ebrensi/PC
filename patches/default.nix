# Registry of every local fix to a nixpkgs package. patches/module.nix turns
# each entry into an overlay, and nags on rebuild once an entry's `checked`
# date is more than a month behind the pinned nixpkgs.
#
# To review: run `check-patches` (from `nix develop`), drop entries that are no
# longer needed, and bump `checked` on the ones that still are.
#
# Entry fields:
#   checked   date (YYYY-MM-DD) the fix was last confirmed necessary
#   dropWhen  "unpatched-builds": a build fix; check-patches builds the stock
#               package and reports whether the fix can go.
#             "upstream-fixed": a behavior fix; the stock package builds either
#               way, so check `upstream` by hand.
#   upstream  (upstream-fixed only) where to look for the fix
#   override  prev: old: { ... } — passed to prev.<name>.overrideAttrs
#   package   prev: <derivation> — replaces prev.<name> outright, for fixes
#               overrideAttrs can't express (e.g. swapping a dependency).
#               Use instead of `override`.
{
  # fastmcp 3.4.7's test_storage_data_structure compares stored OAuth client
  # data against an exact snapshot, and the packaged mcp 1.x adds an `issuer`
  # field to it. Only the test is out of date, so skip it.
  #   https://github.com/NixOS/nixpkgs/issues/607352
  mcp-nixos = {
    checked = "2026-12-25";
    dropWhen = "unpatched-builds";
    package = prev:
      prev.mcp-nixos.override {
        python3Packages = prev.python3Packages.overrideScope (_: pyPrev: {
          fastmcp = pyPrev.fastmcp.overridePythonAttrs (old: {
            disabledTests = old.disabledTests ++ ["test_storage_data_structure"];
          });
        });
      };
  };

  # image-roll 2.1.0 bundles ashpd 0.3.2, which leaves call_method's return
  # type to inference. Newer Rust infers `!` there instead of `()`, and `!`
  # isn't deserializable, so it no longer compiles. Spell out the `()`.
  image-roll = {
    checked = "2026-12-25";
    dropWhen = "unpatched-builds";
    override = _: old: {
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace "$cargoDepsCopy"/source-registry-0/ashpd-0.3.2/src/desktop/dynamic_launcher.rs \
            --replace-fail 'call_method(self.inner(), "Uninstall"' 'call_method::<(), _>(self.inner(), "Uninstall"' \
            --replace-fail $'call_method(\n            self.inner(),\n            "Install"' $'call_method::<(), _>(\n            self.inner(),\n            "Install"'
        '';
    };
  };

  # waytrogen 1.0.1's build.rs finds target/ by going up exactly four levels
  # from OUT_DIR. Newer Cargo nests OUT_DIR one level deeper, so the shell
  # completions land in target/release/ and meson can't find them.
  waytrogen = {
    checked = "2026-12-25";
    dropWhen = "unpatched-builds";
    override = _: old: {
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace build.rs --replace-fail \
            '.parent().unwrap().parent().unwrap().parent().unwrap().parent().unwrap()' \
            '.ancestors().find(|p| p.ends_with("target")).unwrap()'
        '';
    };
  };

  # foot 1.27.0 (still unfixed in 1.29.0 and master) crashes (SIGSEGV) when a key event
  # arrives with no focused terminal. keyboard_key() passes seat->kbd_focus straight to
  # key_press_release() without a NULL check, and key_press_release() then
  # dereferences it (term->conf). fdm_shutdown() clears seat->kbd_focus as
  # soon as a window is destroyed, so the key *release* that follows closing
  # a window lands on a NULL term. cosmic-comp reliably delivers that
  # release, so this fires on nearly every window close.
  #
  # In server mode the crash kills the server process, which takes *every*
  # foot window down at once. Patch adds the missing NULL guards.
  foot = {
    checked = "2026-12-25";
    dropWhen = "upstream-fixed";
    upstream = "https://codeberg.org/dnkl/foot/src/branch/master/input.c (NULL check on seat->kbd_focus in keyboard_key)";
    override = _: old: {
      patches = (old.patches or []) ++ [./foot-null-kbd-focus.patch];
    };
  };
}
