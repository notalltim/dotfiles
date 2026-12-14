# Pure Nix manifest collector for rotate-secrets.
#
# Introspects every age.secrets.<name> across all nixosConfigurations,
# NixOS-integrated home-manager.users, and standalone homeConfigurations,
# deduplicating by repo-relative rekeyFile path so rotate-secrets.sh never
# hardcodes secret names, users, hosts, or file paths.
{ lib, self }:
let
  inherit (lib)
    attrValues
    concatLists
    filter
    foldl'
    hasPrefix
    head
    mapAttrsToList
    optional
    removePrefix
    sort
    unique
    ;

  flakeRoot = builtins.unsafeDiscardStringContext (toString self);
  toRelPath =
    p:
    let
      s = builtins.unsafeDiscardStringContext (toString p);
    in
    if hasPrefix (flakeRoot + "/") s then removePrefix (flakeRoot + "/") s else s;

  depFiles =
    deps:
    let
      list = if builtins.isList deps then deps else attrValues deps;
    in
    map (d: toRelPath d.rekeyFile) (filter (d: (d.rekeyFile or null) != null) list);

  extractSecrets =
    nodeName: secrets:
    concatLists (
      mapAttrsToList (
        id: s:
        optional ((s.rekeyFile or null) != null) (
          let
            gen = s.generator or null;
            rot = s.rotation or { };
          in
          {
            inherit id;
            file = toRelPath s.rekeyFile;
            mode = rot.mode or "pinned";
            group = rot.group or null;
            hasGenerator = gen != null;
            tags = if gen != null then gen.tags or [ ] else [ ];
            dependencies = if gen != null then depFiles (gen.dependencies or [ ]) else [ ];
            passPreviousFile = rot.passPreviousFile or false;
            companionFiles = map toRelPath (rot.companionFiles or [ ]);
            deployPath = rot.deployPath or null;
            deployOwner = rot.deployOwner or null;
            nodes = [ nodeName ];
          }
        )
      ) secrets
    );

  nixosCfgs = self.nixosConfigurations or { };
  homeCfgs = self.homeConfigurations or { };

  allEntries =
    concatLists (
      mapAttrsToList (
        hostName: h:
        extractSecrets "nixos:${hostName}" (h.config.age.secrets or { })
        ++ concatLists (
          mapAttrsToList (userName: u: extractSecrets "hm:${userName}@${hostName}" (u.age.secrets or { })) (
            h.config.home-manager.users or { }
          )
        )
      ) nixosCfgs
    )
    ++ concatLists (
      mapAttrsToList (hmName: h: extractSecrets "hm:${hmName}" (h.config.age.secrets or { })) homeCfgs
    );

  deduped = foldl' (
    acc: entry:
    let
      key = entry.file;
      prev = acc.${key} or null;
    in
    acc
    // {
      ${key} =
        if prev == null then
          entry
        else
          prev
          // {
            tags = unique (prev.tags ++ entry.tags);
            dependencies = unique (prev.dependencies ++ entry.dependencies);
            companionFiles = unique (prev.companionFiles ++ entry.companionFiles);
            nodes = unique (prev.nodes ++ entry.nodes);
            passPreviousFile = prev.passPreviousFile || entry.passPreviousFile;
            deployPath = if prev.deployPath != null then prev.deployPath else entry.deployPath;
            deployOwner = if prev.deployOwner != null then prev.deployOwner else entry.deployOwner;
            group = if prev.group != null then prev.group else entry.group;
          };
    }
  ) { } allEntries;

  modeOrder = {
    auto = 0;
    interactive = 1;
    derived = 2;
    local = 3;
    host-deploy = 4;
    pinned = 5;
  };

  sortedSecrets = sort (
    a: b:
    let
      oa = modeOrder.${a.mode} or 99;
      ob = modeOrder.${b.mode} or 99;
    in
    if oa != ob then oa < ob else a.file < b.file
  ) (attrValues deduped);

  firstCfg =
    if nixosCfgs != { } then
      (head (attrValues nixosCfgs)).config
    else if homeCfgs != { } then
      (head (attrValues homeCfgs)).config
    else
      { };

  masterIdentities = firstCfg.age.rekey.masterIdentities or [ ];
  masterIdentity =
    if masterIdentities != [ ] then
      builtins.unsafeDiscardStringContext (toString (head masterIdentities).identity)
    else
      null;
in
{
  inherit masterIdentity;
  secrets = sortedSecrets;
}
