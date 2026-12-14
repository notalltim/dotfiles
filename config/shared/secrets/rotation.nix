# Declarative rotation metadata attached directly to age.secrets.<name>.
#
# Most secrets need no explicit `rotation` block: `mode` is inferred from
# `generator` (dependencies -> "derived", tag "interactive" -> "interactive",
# tag "local" -> "local", tag "host-deploy" -> "host-deploy", otherwise "auto",
# and secrets without a generator default to "pinned").
{ lib, ... }:
let
  inherit (lib) elem mkOption;
  inherit (lib.types)
    attrsOf
    bool
    enum
    listOf
    nullOr
    path
    str
    submodule
    ;
in
{
  options.age.secrets = mkOption {
    type = attrsOf (
      submodule (submod: {
        options.rotation = {
          mode = mkOption {
            type = enum [
              "auto"
              "local"
              "interactive"
              "derived"
              "host-deploy"
              "pinned"
            ];
            default =
              let
                gen = submod.config.generator;
              in
              if gen == null then
                "pinned"
              else if gen.dependencies != [ ] then
                "derived"
              else if elem "host-deploy" gen.tags then
                "host-deploy"
              else if elem "interactive" gen.tags then
                "interactive"
              else if elem "local" gen.tags then
                "local"
              else
                "auto";
            description = "Rotation category used by rotate-secrets.";
          };

          group = mkOption {
            type = nullOr str;
            default = null;
            description = "Optional display group for collapsing related pinned secrets in `rotate-secrets status`.";
          };

          passPreviousFile = mkOption {
            type = bool;
            default = false;
            description = ''
              Pre-copy the existing .age file into ROTATE_PREV_FILE before running
              `agenix generate -f`, allowing self-rotating API generators to decrypt
              the previous secret without racing `rage -e -o`.
            '';
          };

          companionFiles = mkOption {
            type = listOf path;
            default = [ ];
            description = ''
              Adjacent repo files (e.g. .pub keys) written by this secret's generator
              that should be backed up, rolled back on failure, passed via
              ROTATE_COMPANION_FILE, and staged with git.
            '';
          };

          deployPath = mkOption {
            type = nullOr str;
            default = null;
            description = "Target filesystem path for live SSH deployment of host-deploy identity keys.";
          };

          deployOwner = mkOption {
            type = nullOr str;
            default = null;
            description = "Optional chown owner:group for deployPath on the target host.";
          };
        };
      })
    );
  };
}
