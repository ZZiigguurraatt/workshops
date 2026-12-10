{{- /*
  _helpers.tpl: reusable named snippets ("templates") called with include.
  Files starting with _ are never rendered on their own.
  Comment syntax used throughout: a line like this one is a template comment;
  the dash after the opening braces strips the whitespace before it, so these
  comment lines leave no trace in the rendered YAML.
*/}}

{{- /* boundedName: return the name if it fits, else FAIL with a clear message. Used in place of
       silent truncation, so a too-long generated name is a render-time error the operator can fix
       (by shortening the name or the release/namespace) rather than a silent cut that can collide
       two distinct names onto one object. Call with (dict "name" <full name> "max" <int> "what" <label>). */ -}}
{{- define "workshops.boundedName" -}}
  {{- if gt (len .name) (int .max) -}}
    {{- fail (printf "the generated %s name %q is %d characters, over the %d-character limit; shorten the name (or the release/namespace)" .what .name (len .name) (int .max)) -}}
  {{- end -}}
  {{- .name -}}
{{- end -}}

{{- /* nameSep: the separator between a release (or namespace) and a resource's own name -- a double dash, so you can see where the release name ends. The single place the resource-name join is defined; resourceName, namespacedName and the serviceDefaults.name fallback all use it. */}}
{{- define "workshops.nameSep" -}}--{{- end -}}

{{- /* Resource name: <release>--<item>. Call with (dict "root" $ "name" $name) */}}
{{- define "workshops.resourceName" -}}
  {{- /* join release name and item name with "--" (a double dash marks where the release name ends, so neither name is ambiguous); boundedName fails (not truncates) if it exceeds the 63-char k8s name limit, so two long names can't collide onto one object */ -}}
  {{- include "workshops.boundedName" (dict "name" (printf "%s%s%s" .root.Release.Name (include "workshops.nameSep" .) .name) "max" 63 "what" "resource") -}}
{{- end -}}

{{- /* Selector labels: the labels a Service/Deployment uses to find its pods. Must never change after install. */}}
{{- define "workshops.selectorLabels" -}}
  {{- /* .name is the item name passed in the dict, e.g. "api". Quote both values so an all-digit
         name or release renders as a STRING label, not an integer -- an unquoted numeric label
         value is rejected by the Cilium CRD (and is a surprise elsewhere). */ -}}
app.kubernetes.io/name: {{ .name | quote }}
  {{- /* .root is the chart's top-level context ($), so .root.Release.Name is the release name */}}
app.kubernetes.io/instance: {{ .root.Release.Name | quote }}
{{- end -}}

{{- /* Full label set: the selector labels plus informational labels */}}
{{- define "workshops.labels" -}}
  {{- /* render the selectorLabels snippet with the same dict, inline here */ -}}
{{ include "workshops.selectorLabels" . }}
  {{- /* chart name and version, e.g. workshops-0.1.0 */}}
helm.sh/chart: {{ printf "%s-%s" .root.Chart.Name .root.Chart.Version }}
  {{- /* always "Helm"; marks the object as managed by Helm */}}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
{{- end -}}

{{- /* betterMerge2: merge the OVERRIDES map (arg 1) over the BASE map (arg 0) and
       return the result as YAML; the caller parses it back with fromYaml. Unlike
       Helm's merge, an override value WINS even when it is false, 0, "", {} or []
       -- so an entry can clear a non-empty default. Non-empty nested maps merge
       recursively; scalars, lists, and an empty map ({}) replace the base outright
       (an empty-map override clears a map default rather than no-op merging into it).
       A null override DELETES the key from the result (removes it), rather than
       setting it to null -- so a cleared field doesn't render as `key: null`.
       Differs from the original betterMerge: it copies the base internally and
       RETURNS the result, instead of mutating its first argument in place -- so the
       caller's inputs are never modified, nothing leaks across a range, and no
       deepCopy is needed at the call site. Call with (list $base $overrides) and
       pipe the result through fromYaml. */}}
{{- define "workshops.betterMerge2" -}}
  {{- /* $out starts as a copy of the base (the defaults); a nil base becomes an empty map. Copying keeps the caller's base map unmodified and stops overrides leaking from one range iteration into the next. */ -}}
  {{- $out := deepCopy (index . 0) | default dict -}}
  {{- /* the override values, e.g. a deployment entry's own fields */ -}}
  {{- $overrides := index . 1 -}}
  {{- /* the override must be a map (nil = nothing to merge). A non-map passed by mistake (e.g. a
         list, or a scalar like localPath: true where a map was meant) would make the range below
         fail with a cryptic "range can't iterate" error, so reject it clearly instead. */ -}}
  {{- if and $overrides (not (kindIs "map" $overrides)) -}}
    {{- fail (printf "betterMerge2: the override must be a map, not %v" $overrides) -}}
  {{- end -}}
  {{- /* loop over every override key; a base key with no override keeps its base value */ -}}
  {{- range $k, $v := $overrides -}}
    {{- /* both sides hold a NON-EMPTY map at this key: merge the two nested maps recursively (fromYaml
           turns the recursive call's YAML back into a map). The "not empty" guard is deliberate: an
           empty-map override ({}) is NOT merged here -- it drops to the else branch and REPLACES the
           base map with {}, so an entry can clear a map default by setting it to {}. Without the guard,
           {} would recurse into nothing and leave the default in place (a silent no-op). */ -}}
    {{- if and (kindIs "map" $v) (not (empty $v)) (hasKey $out $k) (kindIs "map" (get $out $k)) -}}
      {{- $_ := set $out $k ((include "workshops.betterMerge2" (list (get $out $k) $v)) | fromYaml) -}}
    {{- else if kindIs "invalid" $v -}}
      {{- /* a null override DELETES the key entirely, rather than setting it to null -- so clearing a
             field with null removes it from the result instead of rendering `key: null` (which some
             typed fields, e.g. string-valued label maps, reject). */ -}}
      {{- $_ := unset $out $k -}}
    {{- else -}}
      {{- /* otherwise replace the base value with the override outright (not a merge): the override
             wins even when it is false, 0, "", {} or [] -- exactly what plain merge will not do (Helm's
             merge skips those as "empty" and keeps the default). */ -}}
      {{- $_ := set $out $k $v -}}
    {{- end -}}
  {{- end -}}
  {{- /* return the merged map as YAML; the caller pipes it through fromYaml to get a map back */ -}}
  {{- $out | toYaml -}}
{{- end -}}

{{- /* A deployment or pvc entry may be a string or a map; returns its name. Called with the entry itself. */}}
{{- define "workshops.entryName" -}}

  {{- /* resolve the name: a plain string is the name itself; a map uses its .name field (which must be text) */ -}}
  {{- $n := "" -}}
  {{- if kindIs "string" . -}}
    {{- $n = . -}}

  {{- /* a map: its name field, which must be there and must be text */ -}}
  {{- else if kindIs "map" . -}}
    {{- $n = required "each map entry in deployments, pvcs, configMaps, secrets and mount lists needs a name" .name -}}

    {{- /* unquoted on/off/yes/no/true/false (and numbers) reach the chart as something other than text */ -}}
    {{- if not (kindIs "string" $n) -}}
      {{- fail (printf "a name was read as %v, not as text: YAML reads unquoted on, off, yes, no, true and false as true/false, so put the name in quotes, e.g. name: \"on\"" $n) -}}
    {{- end -}}

  {{- /* anything else, e.g. an unquoted on in a plain list of names */ -}}
  {{- else -}}
    {{- fail (printf "a list entry was read as %v, not as a name: YAML reads unquoted on, off, yes, no, true and false as true/false, so put the name in quotes, e.g. - \"on\"" .) -}}
  {{- end -}}

  {{- /* the name becomes a metadata.name and an app.kubernetes.io/name label value, so it must be a valid RFC-1123 name and 63 characters or fewer -- label values are NOT truncated the way metadata names are. Same rule the chart applies to Service and port names. */ -}}
  {{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $n) -}}
    {{- fail (printf "name %q must be lowercase letters, digits and '-', starting and ending with a letter or digit (it becomes a Kubernetes resource name and label)" $n) -}}
  {{- end -}}
  {{- if gt (len $n) 63 -}}
    {{- fail (printf "name %q is %d characters; names must be 63 or fewer (the name is also used as a label value, which Kubernetes does not truncate)" $n (len $n)) -}}
  {{- end -}}
  {{- $n -}}
{{- end -}}

{{- /* assertUniqueNames: fail if any entry name repeats in a top-level list, since two entries
       with the same name become two resources with the same metadata.name, which the API server
       rejects on apply. Call with (dict "items" <list> "kind" <singular label, e.g. "pvc">). Each
       entry may be a string or a map; its name comes from workshops.entryName. */ -}}
{{- define "workshops.assertUniqueNames" -}}
  {{- $kind := .kind -}}
  {{- $seen := list -}}
  {{- range .items -}}
    {{- $n := include "workshops.entryName" . -}}
    {{- if has $n $seen -}}
      {{- fail (printf "%s %q is listed more than once in %ss; each entry needs a unique name (it becomes a resource name)" $kind $n $kind) -}}
    {{- end -}}
    {{- $seen = append $seen $n -}}
  {{- end -}}
{{- end -}}

{{- /* namespacedName: <namespace>--<release>--<item>, bounded to .max (boundedName FAILs if over). For cluster-scoped or namespace-disambiguated names (the PV, the pod hostname) -- same join, only the cap differs. Call with (dict "root" $ "name" $name "max" <int> "what" <label>). */}}
{{- define "workshops.namespacedName" -}}
  {{- $sep := include "workshops.nameSep" . -}}
  {{- include "workshops.boundedName" (dict "name" (printf "%s%s%s%s%s" .root.Release.Namespace $sep .root.Release.Name $sep .name) "max" .max "what" .what) -}}
{{- end -}}

{{- /* PV name: PVs are cluster-scoped (not per-namespace), so include the namespace to avoid clashes. Call with (dict "root" $ "name" $name) */}}
{{- define "workshops.pvName" -}}
  {{- /* <namespace>--<release>--<pvc>, max 253 (PV name limit) */ -}}
  {{- include "workshops.namespacedName" (dict "root" .root "name" .name "max" 253 "what" "PersistentVolume") -}}
{{- end -}}

{{- /* createPVCInitHash: the MARKER hash -- a hash of what the init actually does to the volume
       (init.script + the RESOLVED init.chown target only). This is what .pvc-init-done records, what
       the wrapper checks to decide no-op/refuse, and what each wait-gate waits for. Deliberately NOT a
       function of the image or run-as user: bumping those does not change what the volume ends up
       containing, so it must not force a re-init. The Job NAME uses a separate, wider hash
       (init-job.yaml) that does include them, so a template change still makes a fresh Job. Call with
       (dict "script" <init.script> "chown" <resolved chown, "" or "UID:GID">) -- the chown must be the
       RESOLVED numeric target (not a bare true), so the deployment wait-gate and the init Job agree. */ -}}
{{- define "workshops.createPVCInitHash" -}}
  {{- printf "%v|%v" (.script | default "") (.chown | default "") | sha256sum -}}
{{- end -}}

{{- /* imageRef: build a full image reference from an image map {repository, tag, digest}.
       Mirrors deployment.yaml's inline image parsing (keep the two in step): the repository
       may already carry a :tag and/or @digest; an explicit tag/digest field replaces the one
       written in the repository; a registry port (myreg:5000/app) is not mistaken for a tag.
       Returns "" when there is no repository, so the caller can fail with its own context.
       Call with the image map. */ -}}
{{- define "workshops.imageRef" -}}
  {{- $img := . -}}
  {{- /* $base = the repository, taken apart below into name, tag and digest */ -}}
  {{- $base := toString ($img.repository | default "") -}}
  {{- /* a digest written in the repository, e.g. app@sha256:abc */ -}}
  {{- $repoDigest := "" -}}
  {{- if contains "@" $base -}}
    {{- $repoDigest = last (splitList "@" $base) -}}
    {{- $base = first (splitList "@" $base) -}}
  {{- end -}}
  {{- /* a tag written in the repository: after a ":" in the last path part only */ -}}
  {{- $repoTag := "" -}}
  {{- $lastPart := last (splitList "/" $base) -}}
  {{- if contains ":" $lastPart -}}
    {{- $repoTag = last (splitList ":" $lastPart) -}}
    {{- $base = trimSuffix (printf ":%s" $repoTag) $base -}}
  {{- end -}}
  {{- /* the tag setting replaces a tag written in the repository; else the repository's own */ -}}
  {{- $tag := $repoTag -}}
  {{- if $img.tag -}}
    {{- $tag = toString $img.tag -}}
  {{- end -}}
  {{- /* the digest setting replaces a digest written in the repository, the same way */ -}}
  {{- $digest := $repoDigest -}}
  {{- if $img.digest -}}
    {{- $digest = toString $img.digest -}}
  {{- end -}}
  {{- /* rebuild the ref: the name, then ":tag" and "@digest" if there are any ("" when no name) */ -}}
  {{- $ref := $base -}}
  {{- if and $ref $tag -}}
    {{- $ref = printf "%s:%s" $ref $tag -}}
  {{- end -}}
  {{- if and $ref $digest -}}
    {{- $ref = printf "%s@%s" $ref $digest -}}
  {{- end -}}
  {{- $ref -}}
{{- end -}}

{{- /*
  initWrapper: the script the PVC's init Job runs (templates/init-job.yaml).
  Called with (dict "name" <pvc> "script" <init.script> "chown" <init.chown> "hash" <init hash>).
  The Job runs it once, when the PVC is first created: the pvc's init.script first
  (if any), then, if the pvc sets init.chown, hand the whole PVC to that user with
  chown -R (so the order is always init.script, then chown). Two markers in the PVC
  root, named neutrally (no chart, release or namespace), so a PVC reused by another
  release still sees them, track state:
    .pvc-init-started  a run has begun; removed when it finishes
    .pvc-init-done     a run has finished; holds the init hash it finished for
  On any later run the wrapper refuses to redo work rather than guess: a .pvc-init-done
  whose hash matches is a no-op (exit 0); a .pvc-init-done with a different hash (the
  init settings changed), or a leftover .pvc-init-started (a run died part-way), is a
  hard error (exit 1) that tells the operator to delete both markers and the Job by
  hand. So init.script/init.chown run exactly once per PVC unless a human intervenes.
  See the README ("init.script and init.chown").
*/}}
{{- define "workshops.initWrapper" -}}
set -e
started="$HOME/.pvc-init-started"
done_file="$HOME/.pvc-init-done"
hash="{{ .hash }}"

# already finished? a matching hash is a no-op; a different one means the init
# settings changed under a PVC that was already set up -- refuse, don't silently redo
if [ -e "$done_file" ]; then
  if [ "$(cat "$done_file")" = "$hash" ]; then
    echo "{{ .name }}: already initialized for $hash, nothing to do"
    exit 0
  fi
  echo "{{ .name }}: ERROR -- this PVC was initialized for '$(cat "$done_file")', but the init settings are now '$hash'. init.script/init.chown run only once, when the PVC is first created; to re-run them, delete .pvc-init-done and .pvc-init-started in the PVC and delete this Job, then upgrade." >&2
  exit 1
fi

# a started marker with no done marker means a previous run died part-way; refuse to
# re-run on its own, since a half-finished init.script may have left the PVC in a bad state
if [ -e "$started" ]; then
  echo "{{ .name }}: ERROR -- a previous init run did not finish (.pvc-init-started is present but .pvc-init-done is not). Inspect the PVC, then delete both markers and this Job to retry." >&2
  exit 1
fi

touch "$started"
echo "{{ .name }}: initializing"

  {{- /* the pvc's own script first, in a subshell so a cd or exit in it can't skip the chown below */}}
  {{- if .script }}
(
{{ .script }}
)
  {{- end }}

  {{- /* then, with init.chown, hand the whole pvc to that user */}}
  {{- if .chown }}
chown -R {{ .chown }} "$HOME"
  {{- end }}

# record the hash we finished for, make it readable by everyone so a non-root wait-gate can
# read it whatever the init image's umask, then drop the started marker
echo "$hash" > "$done_file"
chmod a+r "$done_file"
rm -f "$started"
echo "{{ .name }}: initialized"
{{- end -}}

{{- /*
  identity: who one deployment runs as -- the single source of truth for runAsUser,
  root-ness and the derived gid. Everything downstream (the sshd login uid, fsGroup,
  the init Job's uid and the volume group) derives from it, so the image's USER never
  decides anything. Returns JSON {runAsUser, root, gid, users} (read back with fromJson):
    runAsUser  the numeric uid the pod runs as (required on every deployment)
    root       true when runAsUser is 0
    gid        the derived group id (= runAsUser), used as runAsGroup and fsGroup
    users      the deployment-level identity list [{name, uid, gid}] for a ROOT pod
               (gid = uid); empty for a non-root pod, whose one login user takes its
               uid from runAsUser.
  Called with (dict "root" $ "cfg" <the entry's settings> "name" <deployment name>).
*/}}
{{- define "workshops.identity" -}}
  {{- $name := .name -}}
  {{- $cfg := .cfg | default dict -}}
  {{- $d := .root.Values.deploymentDefaults -}}
  {{- /* one merge resolves runAsUser and the users list from the entry over deploymentDefaults */ -}}
  {{- $merged := (include "workshops.betterMerge2" (list $d $cfg)) | fromYaml -}}
  {{- /* removed settable group fields: a clear "moved" error if an old config still sets one */ -}}
  {{- range $k := list "runAsGroup" "fsGroup" -}}
    {{- if and (hasKey $merged $k) (not (kindIs "invalid" (get $merged $k))) -}}
      {{- fail (printf "deployment %q: %s was removed -- the group is now derived from runAsUser (used as both runAsGroup and fsGroup for a non-root pod). Remove %s." $name $k $k) -}}
    {{- end -}}
  {{- end -}}
  {{- /* runAsUser is required on every deployment (on the entry or in deploymentDefaults); a numeric uid, 0 for root */ -}}
  {{- if not (and (hasKey $merged "runAsUser") (not (kindIs "invalid" $merged.runAsUser))) -}}
    {{- fail (printf "deployment %q: runAsUser is required -- a numeric uid (0 for root). Set it on the deployment, or in deploymentDefaults.runAsUser for a chart-wide default." $name) -}}
  {{- end -}}
  {{- $ru := $merged.runAsUser -}}
  {{- /* a numeric uid only: reject a string, bool, list or map. Sprig's int() turns a non-scalar (a
         list or map) into 0, which the root check below would otherwise read as root (runAsUser: 0) --
         silently giving a malformed value the most privileged identity. */ -}}
  {{- if or (kindIs "string" $ru) (kindIs "bool" $ru) (kindIs "slice" $ru) (kindIs "map" $ru) -}}
    {{- fail (printf "deployment %q: runAsUser must be a numeric uid, not %v" $name $ru) -}}
  {{- end -}}
  {{- /* a whole number: a uid is an integer, so a fractional value is a mistake; int() would silently
         floor it (1000.7 -> 1000) rather than flag it */ -}}
  {{- if ne (floor (float64 $ru)) (float64 $ru) -}}
    {{- fail (printf "deployment %q: runAsUser must be a whole number, not %v" $name $ru) -}}
  {{- end -}}
  {{- if lt (int $ru) 0 -}}
    {{- fail (printf "deployment %q: runAsUser must be >= 0, not %v" $name $ru) -}}
  {{- end -}}
  {{- $root := eq (int $ru) 0 -}}
  {{- /* the identity users list: ONLY for a root pod. Each entry is {name, uid}; its gid = its uid. */ -}}
  {{- $rawUsers := $merged.users | default list -}}
  {{- if not (kindIs "slice" $rawUsers) -}}
    {{- fail (printf "deployment %q: users must be a list of {name, uid} identity entries, not %v" $name $rawUsers) -}}
  {{- end -}}
  {{- if and (not $root) (gt (len $rawUsers) 0) -}}
    {{- fail (printf "deployment %q: a users list is only for a root pod (runAsUser: 0); a non-root deployment has one identity -- its runAsUser. Remove users, or set runAsUser: 0." $name) -}}
  {{- end -}}
  {{- $users := list -}}
  {{- if $root -}}
    {{- $names := list -}}
    {{- $uids := list -}}
    {{- range $u := $rawUsers -}}
      {{- if not (kindIs "map" $u) -}}
        {{- fail (printf "deployment %q: each users entry must be a map {name, uid}, not %v" $name $u) -}}
      {{- end -}}
      {{- range $k, $_v := $u -}}
        {{- if not (has $k (list "name" "uid")) -}}
          {{- fail (printf "deployment %q: a users entry has an unexpected key %q; only name and uid are allowed (a user's keys and home go under sshd.users, matched by name)" $name $k) -}}
        {{- end -}}
      {{- end -}}
      {{- if or (not (kindIs "string" $u.name)) (not (regexMatch "^[a-z_][a-z0-9_-]{0,31}$" (toString $u.name))) -}}
        {{- fail (printf "deployment %q: users entry name %v must be a Linux user name (lowercase letters, digits, '_' and '-', starting with a letter or '_', quoted if YAML might read it as true/false)" $name $u.name) -}}
      {{- end -}}
      {{- if has (toString $u.name) (list "root" "_apt" "nobody" "sshd") -}}
        {{- fail (printf "deployment %q: users entry %q is a system account the chart generates; for root login use sshd.rootAuthorizedKeys" $name $u.name) -}}
      {{- end -}}
      {{- if has $u.name $names -}}
        {{- fail (printf "deployment %q: users entry %q is listed twice" $name $u.name) -}}
      {{- end -}}
      {{- $names = append $names $u.name -}}
      {{- if or (not (hasKey $u "uid")) (kindIs "string" $u.uid) (kindIs "bool" $u.uid) -}}
        {{- fail (printf "deployment %q: users entry %q needs a numeric uid like 1001" $name $u.name) -}}
      {{- end -}}
      {{- if le (int $u.uid) 0 -}}
        {{- fail (printf "deployment %q: users entry %q uid must be a normal, non-root uid (>0), not %v (the pod itself is root via runAsUser: 0)" $name $u.name $u.uid) -}}
      {{- end -}}
      {{- if has (int $u.uid) (list 42 100 65534) -}}
        {{- fail (printf "deployment %q: users entry %q uid %v clashes with a system account the chart generates (_apt 42, sshd 100, nobody 65534)" $name $u.name $u.uid) -}}
      {{- end -}}
      {{- if has (int $u.uid) $uids -}}
        {{- fail (printf "deployment %q: two users entries share uid %v; each needs its own" $name $u.uid) -}}
      {{- end -}}
      {{- $uids = append $uids (int $u.uid) -}}
      {{- $users = append $users (dict "name" $u.name "uid" (int $u.uid) "gid" (int $u.uid)) -}}
    {{- end -}}
  {{- end -}}
  {{- toJson (dict "runAsUser" (int $ru) "root" $root "gid" (int $ru) "users" $users) -}}
{{- end -}}

{{- /*
  deploymentMounts: the set of PVC names one deployment mounts -- its pvcs list plus,
  when sshd is enabled, each login user's homePVC. Returns a JSON list (read back with
  fromJson). Used by workshops.pvcMounters to invert deployments into a per-PVC mounter
  map. Called with (dict "root" $ "cfg" <entry settings> "name" <deployment name>).
*/}}
{{- define "workshops.deploymentMounts" -}}
  {{- $name := .name -}}
  {{- $cfg := .cfg | default dict -}}
  {{- $d := .root.Values.deploymentDefaults -}}
  {{- $merged := (include "workshops.betterMerge2" (list $d $cfg)) | fromYaml -}}
  {{- $names := list -}}
  {{- range $rm := ($merged.pvcs | default list) -}}
    {{- $names = append $names (include "workshops.entryName" $rm) -}}
  {{- end -}}
  {{- $sshd := (include "workshops.sshd" (dict "root" .root "cfg" $cfg "name" $name)) | fromJson -}}
  {{- if $sshd.enabled -}}
    {{- range $u := $sshd.users -}}
      {{- if $u.homePVC -}}
        {{- $names = append $names $u.homePVC -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- toJson (uniq $names) -}}
{{- end -}}

{{- /*
  pvcMounters: invert every deployment's mounts into a per-PVC map, and enforce the
  cross-deployment group/node rules. Returns JSON {pvcName: {hasNonRoot, hasRoot, gid,
  nodeSelector, homeUser}} (read back with fromJson):
    hasNonRoot  a non-root deployment mounts this PVC
    hasRoot     a root deployment mounts this PVC
    gid         the single runAsUser-gid shared by its NON-ROOT mounters (meaningful only
                when hasNonRoot; the group guard makes them agree). Root mounters are wildcards.
    nodeSelector the nodeSelector the PVC's init Job should use: the localPath node for a
                local-path PVC, else the mounters' agreed nodeSelector for a ReadWriteOnce
                PVC, else {} (ReadWriteMany is node-unconstrained).
    homeUser    the uid of the user whose homePVC this is (-1 if none), for deriving an
                init.chown: true target.
  Enforces: the group guard (non-root mounters of one PVC must share a uid) and the ReadWriteOnce
  nodeSelector agreement. Called with (dict "root" $).
*/}}
{{- define "workshops.pvcMounters" -}}
  {{- $root := .root -}}
  {{- /* pvc configs by name, for access mode and localPath */ -}}
  {{- $pvcByName := dict -}}
  {{- range $pvc := $root.Values.pvcs -}}
    {{- $_ := set $pvcByName (include "workshops.entryName" $pvc) (ternary $pvc dict (kindIs "map" $pvc)) -}}
  {{- end -}}
  {{- /* accumulate mounters per pvc */ -}}
  {{- $acc := dict -}}
  {{- range $dep := $root.Values.deployments -}}
    {{- $dname := include "workshops.entryName" $dep -}}
    {{- $dcfg := ternary $dep dict (kindIs "map" $dep) -}}
    {{- $id := (include "workshops.identity" (dict "root" $root "cfg" $dcfg "name" $dname)) | fromJson -}}
    {{- $merged := (include "workshops.betterMerge2" (list $root.Values.deploymentDefaults $dcfg)) | fromYaml -}}
    {{- /* a replicas: 0 (turned-off) deployment is still counted as a mounter, on purpose. It stays the
           source of its PVCs' init-Job derivation (the init uid, and an init.chown: true home target),
           which the per-PVC init Job needs even while the deployment runs no pods -- the Job prepares the
           volume for when it is scaled back up. And a uid or nodeSelector it would mount with is a LATENT
           conflict: scaling it up would then cause the very group-flip or ReadWriteOnce cross-node
           deadlock the group and nodeSelector guards exist to prevent, so flagging it now, at render time,
           is better than a silent runtime break on scale-up. */ -}}
    {{- $nsel := $merged.nodeSelector | default dict -}}
    {{- $mounts := (include "workshops.deploymentMounts" (dict "root" $root "cfg" $dcfg "name" $dname)) | fromJsonArray -}}
    {{- /* homePVC -> the login users that call it home, as {name, uid}. Keyed by homePVC to a LIST (not
           a single uid), so two users in one deployment that share a homePVC both show up -- the reduce
           below then rejects a PVC claimed by more than one distinct user name. */ -}}
    {{- $homeByPvc := dict -}}
    {{- $sshd := (include "workshops.sshd" (dict "root" $root "cfg" $dcfg "name" $dname)) | fromJson -}}
    {{- if $sshd.enabled -}}
      {{- range $u := $sshd.users -}}
        {{- if $u.homePVC -}}
          {{- $_ := set $homeByPvc $u.homePVC (append (get $homeByPvc $u.homePVC | default list) (dict "name" $u.name "uid" (int $u.uid))) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- range $pn := $mounts -}}
      {{- if not (hasKey $acc $pn) -}}
        {{- $_ := set $acc $pn (dict "mounters" list "homeUsers" list) -}}
      {{- end -}}
      {{- $entry := get $acc $pn -}}
      {{- $_ := set $entry "mounters" (append $entry.mounters (dict "deployment" $dname "uid" (int $id.runAsUser) "root" $id.root "gid" (int $id.gid) "nodeSelector" $nsel)) -}}
      {{- if hasKey $homeByPvc $pn -}}
        {{- $_ := set $entry "homeUsers" (concat $entry.homeUsers (get $homeByPvc $pn)) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- /* reduce per pvc: group guard, nodeSelector agreement, home derivation */ -}}
  {{- $out := dict -}}
  {{- range $pn, $entry := $acc -}}
    {{- $gids := list -}}
    {{- $hasRoot := false -}}
    {{- $hasNonRoot := false -}}
    {{- $nsels := list -}}
    {{- $nonRootDeploys := list -}}
    {{- range $m := $entry.mounters -}}
      {{- if $m.root -}}
        {{- $hasRoot = true -}}
      {{- else -}}
        {{- $hasNonRoot = true -}}
        {{- if not (has $m.gid $gids) -}}
          {{- $gids = append $gids $m.gid -}}
        {{- end -}}
        {{- $nonRootDeploys = append $nonRootDeploys (printf "%s (uid %d)" $m.deployment (int $m.uid)) -}}
      {{- end -}}
      {{- /* collect distinct NON-EMPTY nodeSelectors, for ReadWriteOnce agreement */ -}}
      {{- if $m.nodeSelector -}}
        {{- $js := toJson $m.nodeSelector -}}
        {{- if and (ne $js "{}") (not (has $js $nsels)) -}}
          {{- $nsels = append $nsels $js -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- /* group guard: the PVC's non-root mounters must share one runAsUser-gid */ -}}
    {{- if gt (len $gids) 1 -}}
      {{- fail (printf "pvc %q is mounted by non-root deployments running as different users: %s. They must share one runAsUser, because Kubernetes gives a mounted volume to a single group per mount and the last mount would flip its ownership away from the others. Give them the same runAsUser, or use separate PVCs." $pn (join ", " $nonRootDeploys)) -}}
    {{- end -}}
    {{- $gid := 0 -}}
    {{- if $hasNonRoot -}}
      {{- $gid = first $gids -}}
    {{- end -}}
    {{- /* nodeSelector for the init Job, by access mode */ -}}
    {{- $pvcCfg := get $pvcByName $pn | default dict -}}
    {{- $pm := (include "workshops.betterMerge2" (list $root.Values.pvcDefaults $pvcCfg)) | fromYaml -}}
    {{- $rwx := has "ReadWriteMany" ($pm.accessModes | default (list "ReadWriteOnce")) -}}
    {{- $lp := $pvcCfg.localPath | default dict -}}
    {{- $initNodeSel := dict -}}
    {{- if $lp.node -}}
      {{- $initNodeSel = dict "kubernetes.io/hostname" (toString $lp.node) -}}
    {{- else if not $rwx -}}
      {{- if gt (len $nsels) 1 -}}
        {{- fail (printf "pvc %q is ReadWriteOnce and mounted by deployments with different nodeSelectors; a ReadWriteOnce volume lives on one node, so its mounters (and its init Job, if it has one) must share a nodeSelector. Make them match, or use ReadWriteMany." $pn) -}}
      {{- else if eq (len $nsels) 1 -}}
        {{- $initNodeSel = (first $nsels) | fromJson -}}
      {{- end -}}
    {{- end -}}
    {{- /* home-user derivation: at most one DISTINCT user (by name) may call this their homePVC. Dedup by
           name -- the same user name appearing on two deployments that mount it is fine (they share one
           home), but two different users (alice, bob) pointing at one homePVC is rejected, since the
           deployment would mount it at only one /home/<name> and silently drop the other. */ -}}
    {{- $homeNames := list -}}
    {{- $homeUser := -1 -}}
    {{- range $h := $entry.homeUsers -}}
      {{- if not (has $h.name $homeNames) -}}
        {{- $homeNames = append $homeNames $h.name -}}
        {{- $homeUser = int $h.uid -}}
      {{- end -}}
    {{- end -}}
    {{- if gt (len $homeNames) 1 -}}
      {{- fail (printf "pvc %q is the homePVC of more than one user (%s); a home PVC belongs to one user -- give each user its own homePVC" $pn (join ", " $homeNames)) -}}
    {{- end -}}
    {{- $_ := set $out $pn (dict "hasNonRoot" $hasNonRoot "hasRoot" $hasRoot "gid" (int $gid) "nodeSelector" $initNodeSel "homeUser" $homeUser) -}}
  {{- end -}}
  {{- toJson $out -}}
{{- end -}}

{{- /*
  resolveChown: the numeric init.chown target for one PVC, "" when it has none. init.chown
  may be an explicit numeric "UID:GID" (or "UID"), or the sentinel true -- which derives the
  target from the PVC's home user (its homePVC login uid, as UID:UID). Both the deployment
  wait-gate and the init Job resolve it through here, so the marker hash they compute agrees.
  Called with (dict "name" <pvc> "init" <init block> "mounters" <pvcMounters map>).
*/}}
{{- define "workshops.resolveChown" -}}
  {{- $name := .name -}}
  {{- $init := .init | default dict -}}
  {{- $mounters := .mounters -}}
  {{- $c := "" -}}
  {{- if hasKey $init "chown" -}}
    {{- if kindIs "bool" $init.chown -}}
      {{- if $init.chown -}}
        {{- $mi := get $mounters $name | default dict -}}
        {{- if lt (int ($mi.homeUser | default -1)) 0 -}}
          {{- fail (printf "pvc %q: init.chown: true derives the target UID:GID from the PVC's home user, but this PVC is not any user's homePVC; give an explicit numeric target like init.chown: \"1001:1001\"" $name) -}}
        {{- end -}}
        {{- $c = printf "%d:%d" (int $mi.homeUser) (int $mi.homeUser) -}}
      {{- end -}}
    {{- else if not (kindIs "invalid" $init.chown) -}}
      {{- /* any non-bool, non-null value is a target. Gate on kind, NOT truthiness: an unquoted numeric 0
             is falsy, so `if $init.chown` would silently drop `chown: 0` -- now it resolves to "0" and
             chowns to root, consistent with the quoted "0". A null (chown: ~) is left as no chown. */ -}}
      {{- $c = toString $init.chown -}}
      {{- if not (regexMatch "^[0-9]+(:[0-9]+)?$" $c) -}}
        {{- fail (printf "pvc %q: init.chown must be a numeric UID or UID:GID like \"1001:1001\" (or true to derive it from the home user), not %q" $name $c) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $c -}}
{{- end -}}

{{- /*
  sshd settings for one deployment, as JSON (read back with fromJson).
  Called with (dict "root" $ "cfg" <the entry's settings> "name" <deployment name>).
  Root-ness, the login uid and gid come from workshops.identity (not from sshd itself);
  each remaining field is the entry's sshd value if it has that key, else
  deploymentDefaults.sshd's, plus worked-out values: users (login config, uid/gid joined
  from identity), port, service and cmName.
*/}}
{{- define "workshops.sshd" -}}
  {{- $name := .name -}}
  {{- /* identity is the source of truth for root-ness, the login uid and the gid */ -}}
  {{- $id := (include "workshops.identity" (dict "root" .root "cfg" .cfg "name" $name)) | fromJson -}}
  {{- /* $s = the entry's own sshd block folded over deploymentDefaults.sshd with betterMerge2:
         service (a nested map) deep-merges field by field, while scalars and lists replace -- so an
         entry's false, [] or a cleared field counts over a non-empty default. */ -}}
  {{- $s := (include "workshops.betterMerge2" (list (.root.Values.deploymentDefaults.sshd | default dict) (.cfg.sshd | default dict))) | fromYaml -}}
  {{- /* removed: sshd.root -- a root sshd is now simply a root pod (runAsUser: 0) */ -}}
  {{- if hasKey $s "root" -}}
    {{- fail (printf "deployment %q: sshd.root was removed -- a root sshd is now a root pod. Set runAsUser: 0 on the deployment (and list its login users under the deployment-level users:), then remove sshd.root." $name) -}}
  {{- end -}}
  {{- /* carry identity into the settings so sshdFiles / sshdStart and deployment.yaml read one place */ -}}
  {{- $_ := set $s "root" $id.root -}}
  {{- $_ := set $s "runAsUser" (int $id.runAsUser) -}}
  {{- $_ := set $s "gid" (int $id.gid) -}}
  {{- /* $users = the login users, checked and joined to identity; only worked out when sshd is enabled */ -}}
  {{- $users := list -}}

  {{- /* sshd on: check the users list */ -}}
  {{- if $s.enabled -}}
    {{- /* for a root pod, the identity users list (name -> {uid, gid}) the sshd users join against */ -}}
    {{- $byName := dict -}}
    {{- range $iu := $id.users -}}
      {{- $_ := set $byName $iu.name $iu -}}
    {{- end -}}
    {{- /* names seen so far, to catch a duplicate */ -}}
    {{- $names := list -}}

    {{- /* at least one user */ -}}
    {{- if or (not (kindIs "slice" $s.users)) (not $s.users) -}}
      {{- fail (printf "deployment %q: sshd needs at least one login user in sshd.users, or sshd.enabled: false" $name) -}}
    {{- end -}}

    {{- /* root login (rootAuthorizedKeys) needs the pod itself to be root */ -}}
    {{- if and (not $id.root) (gt (len ($s.rootAuthorizedKeys | default list)) 0) -}}
      {{- fail (printf "deployment %q: sshd.rootAuthorizedKeys has keys, but root login needs the pod to run as root (runAsUser: 0); set runAsUser: 0, or remove the keys (if they come from deploymentDefaults.sshd, set rootAuthorizedKeys: [] on this deployment)" $name) -}}
    {{- end -}}

    {{- /* a non-root sshd can only log in the one user it runs as */ -}}
    {{- if and (not $id.root) (gt (len $s.users) 1) -}}
      {{- fail (printf "deployment %q: sshd.users has %d users, but a non-root sshd can only log in the one user it runs as; use a root pod (runAsUser: 0) with a deployment-level users list for several users" $name (len $s.users)) -}}
    {{- end -}}

    {{- /* each user */ -}}
    {{- range $u := $s.users -}}

      {{- /* a login user is a map {name, authorizedKeys, homePVC} */ -}}
      {{- if not (kindIs "map" $u) -}}
        {{- fail (printf "deployment %q: each sshd.users entry must be a map {name, authorizedKeys, homePVC}, not %v" $name $u) -}}
      {{- end -}}

      {{- /* removed per-user identity fields: uid/gid/group/home/shell no longer live under sshd */ -}}
      {{- range $k, $_v := $u -}}
        {{- if not (has $k (list "name" "authorizedKeys" "homePVC")) -}}
          {{- fail (printf "deployment %q: sshd user %q has an unexpected key %q -- sshd.users entries take only name, authorizedKeys and homePVC now. The old public-keys field `keys` is now `authorizedKeys`; uid/gid/group/home/shell were removed (the uid is runAsUser for a non-root pod, or comes from the deployment-level users list for a root pod)." $name ($u.name | default "?") $k) -}}
        {{- end -}}
      {{- end -}}

      {{- /* the name: a Linux user name (lowercase letters, digits, '_' and '-'), quoted if YAML might read it as true/false */ -}}
      {{- if or (not (kindIs "string" $u.name)) (not (regexMatch "^[a-z_][a-z0-9_-]{0,31}$" (toString $u.name))) -}}
        {{- fail (printf "deployment %q: sshd user name %v must be a Linux user name: lowercase letters, digits, '_' and '-', starting with a letter or '_' (and quoted if YAML might read it as true/false)" $name $u.name) -}}
      {{- end -}}

      {{- /* not one of the generated system accounts or groups (the login user's group is its own name,
             so it must also avoid the generated group names tty/nogroup); root logs in with
             rootAuthorizedKeys instead */ -}}
      {{- if has (toString $u.name) (list "root" "_apt" "nobody" "sshd" "tty" "nogroup") -}}
        {{- fail (printf "deployment %q: sshd user %q is a system account or group the chart generates (root, _apt, nobody, sshd, tty, nogroup); use a different name (for root use sshd.rootAuthorizedKeys)" $name $u.name) -}}
      {{- end -}}

      {{- /* each name once */ -}}
      {{- if has $u.name $names -}}
        {{- fail (printf "deployment %q: sshd user %q is listed twice" $name $u.name) -}}
      {{- end -}}
      {{- $names = append $names $u.name -}}

      {{- /* resolve the login uid/gid: a root pod joins the deployment users list by name; a non-root
             pod's one user takes the pod's runAsUser (there is no per-user uid under sshd anymore) */ -}}
      {{- $uid := $id.runAsUser -}}
      {{- if $id.root -}}
        {{- if not (hasKey $byName $u.name) -}}
          {{- fail (printf "deployment %q: sshd user %q is not in the deployment's users list; add it there with a uid (users: [{name: %s, uid: ...}]) -- sshd.users is login config (keys + home), matched to an identity by name" $name $u.name $u.name) -}}
        {{- end -}}
        {{- $uid = (get $byName $u.name).uid -}}
      {{- end -}}
      {{- /* the login uid (= runAsUser for a non-root pod) must not collide with a system account the
             chart writes into the generated /etc/passwd, or getpwuid resolves the wrong account -- its
             home and shell. A root pod's uids come from the users list, already checked in
             workshops.identity, but re-checking here is harmless. */ -}}
      {{- if has (int $uid) (list 42 100 65534) -}}
        {{- fail (printf "deployment %q: sshd login user %q resolves to uid %v, which clashes with a system account the chart generates (_apt 42, sshd 100, nobody 65534); use a different runAsUser" $name $u.name $uid) -}}
      {{- end -}}
      {{- $users = append $users (dict "name" $u.name "uid" (int $uid) "gid" (int $uid) "group" (toString $u.name) "home" (printf "/home/%s" $u.name) "shell" "/bin/bash" "authorizedKeys" ($u.authorizedKeys | default list) "homePVC" ($u.homePVC | default "")) -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $s "users" $users -}}
  {{- /* $port = the port sshd listens on inside the pod: sshd.port if set */ -}}
  {{- $port := $s.port -}}

  {{- /* not set: 2222 for a non-root sshd (ports below 1024 need root), else 22 */ -}}
  {{- if not $port -}}
    {{- $port = ternary 2222 22 (not $id.root) -}}
  {{- end -}}
  {{- $_ := set $s "port" (int $port) -}}
  {{- /* hostKeySecretName = the Secret sshd mounts for its host key. hostKeySecret is a FULL name used as-is (point at any Secret, incl. a shared/external one) and wins when set; otherwise shortHostKeySecret is a SHORT name prefixed with the release via resourceName (<release>--<short>), defaulting to host-key -- so a chart-created "host-key" Secret is used with no extra config, and it's release-portable. */ -}}
  {{- $hks := $s.hostKeySecret -}}
  {{- if not $hks -}}
    {{- $hks = include "workshops.resourceName" (dict "root" .root "name" ($s.shortHostKeySecret | default "host-key")) -}}
  {{- end -}}
  {{- $_ := set $s "hostKeySecretName" $hks -}}

  {{- /* a non-root sshd can't bind a privileged port (<1024); an explicit low port renders fine
         but sshd fails to bind at pod start. Reject it with a clear message. The non-root default
         (2222) is already >=1024, so this only bites an explicit low sshd.port. */ -}}
  {{- if and (not $id.root) (lt (int $port) 1024) -}}
    {{- fail (printf "deployment %q: sshd.port %v is privileged (<1024) but the pod is non-root (runAsUser %v); a non-root sshd can't bind it -- use a port >= 1024 (e.g. 2222), or run the pod as root (runAsUser: 0)" $name $port $id.runAsUser) -}}
  {{- end -}}
  {{- /* cmName = the generated ConfigMap's name: <release>--<deployment>-sshd. Built via resourceName so it shares the release--name separator and the collision check in sshd.yaml (which compares resourceName output to this) still matches */ -}}
  {{- $_ := set $s "cmName" (include "workshops.resourceName" (dict "root" .root "name" (printf "%s-sshd" .name))) -}}
  {{- toJson $s -}}
{{- end -}}

{{- /*
  The generated sshd files, as YAML (file name -> contents): the data of the sshd ConfigMap.
  Called with the settings from workshops.sshd.
*/}}
{{- define "workshops.sshdFiles" -}}
  {{- /* $s = the settings; $files = the files being built */ -}}
  {{- $s := . -}}
  {{- $files := dict -}}
  {{- /* /etc/passwd: the system accounts sshd and the image need, then one line per login user: name:x:uid:gid:name:home:shell */ -}}
  {{- $passwd := list "root:x:0:0:root:/root:/bin/bash" "_apt:x:42:65534::/nonexistent:/usr/sbin/nologin" "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin" "sshd:x:100:65534::/run/sshd:/usr/sbin/nologin" -}}
  {{- /* /etc/group: tty is used by sshd for terminals; then one line per group the users use */ -}}
  {{- $group := list "root:x:0:" "tty:x:5:" "nogroup:x:65534:" -}}
  {{- $groupsDone := list -}}

  {{- /* each login user: a passwd line, and a group line the first time its group comes up */ -}}
  {{- range $u := $s.users -}}
    {{- $passwd = append $passwd (printf "%s:x:%d:%d:%s:%s:%s" $u.name (int $u.uid) (int $u.gid) $u.name $u.home $u.shell) -}}

    {{- /* the group, once */ -}}
    {{- if not (has $u.group $groupsDone) -}}
      {{- $group = append $group (printf "%s:x:%d:" $u.group (int $u.gid)) -}}
      {{- $groupsDone = append $groupsDone $u.group -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $files "passwd" (printf "%s\n" (join "\n" $passwd)) -}}
  {{- $_ := set $files "group" (printf "%s\n" (join "\n" $group)) -}}

  {{- /* root mode only: /etc/shadow with "*" (no password, not locked); a root sshd refuses key logins for accounts marked locked ("!") */ -}}
  {{- if $s.root -}}
    {{- $shadow := list -}}

    {{- /* one line per system account */ -}}
    {{- range $a := list "root" "_apt" "nobody" "sshd" -}}
      {{- $shadow = append $shadow (printf "%s:*:20000:0:99999:7:::" $a) -}}
    {{- end -}}

    {{- /* one line per login user */ -}}
    {{- range $u := $s.users -}}
      {{- $shadow = append $shadow (printf "%s:*:20000:0:99999:7:::" $u.name) -}}
    {{- end -}}
    {{- $_ := set $files "shadow" (printf "%s\n" (join "\n" $shadow)) -}}
  {{- end -}}
  {{- /* $rootLogin = whether root may log in: root mode, with at least one key for root */ -}}
  {{- $rootLogin := and $s.root (gt (len ($s.rootAuthorizedKeys | default list)) 0) -}}
  {{- /* $conf = the sshd config lines */ -}}
  {{- $conf := list -}}

  {{- /* extraConfig goes first: sshd keeps the first value it reads, so these lines win over the generated ones below */ -}}
  {{- if $s.extraConfig -}}
    {{- $conf = append $conf "# from sshd.extraConfig (first, so it wins over the lines below)" -}}
    {{- $conf = append $conf (trim $s.extraConfig) -}}
  {{- end -}}
  {{- $conf = append $conf "# generated by the workshops chart from the deployment's sshd settings" -}}
  {{- $conf = append $conf (printf "Port %d" (int $s.port)) -}}
  {{- $conf = append $conf "HostKey /etc/ssh/host_keys/ssh_host_ed25519_key" -}}
  {{- $conf = append $conf "PidFile /tmp/sshd.pid" -}}
  {{- $conf = append $conf "AuthorizedKeysFile /etc/ssh/authorized_keys/%u" -}}
  {{- $conf = append $conf "PasswordAuthentication no" -}}
  {{- $conf = append $conf "KbdInteractiveAuthentication no" -}}
  {{- $conf = append $conf (printf "PermitRootLogin %s" (ternary "prohibit-password" "no" $rootLogin)) -}}
  {{- $conf = append $conf "UsePAM no" -}}
  {{- $_ := set $files "00-k8s.conf" (printf "%s\n" (join "\n" $conf)) -}}

  {{- /* each login user's public keys, one per line, in keys-<name> */ -}}
  {{- range $u := $s.users -}}
    {{- $_ := set $files (printf "keys-%s" $u.name) (printf "%s\n" (join "\n" $u.authorizedKeys)) -}}
  {{- end -}}

  {{- /* root's public keys, only when root may log in */ -}}
  {{- if $rootLogin -}}
    {{- $_ := set $files "root-keys" (printf "%s\n" (join "\n" $s.rootAuthorizedKeys)) -}}
  {{- end -}}
  {{- toYaml $files -}}
{{- end -}}

{{- /*
  A deployment's Services, as JSON {"list": [...]} (read back with fromJson): its own services list
  plus sshd's Service when sshd is enabled. Each: name, fullName, type, externalIPs, and
  ports [{name, port, containerPort, protocol}]. Checked here once, for service.yaml and deployment.yaml.
  Called with (dict "root" $ "cfg" <the entry's settings> "name" <deployment name> "sshd" <settings from workshops.sshd>).
*/}}
{{- define "workshops.services" -}}
  {{- /* $root = the chart's top-level context, saved because the dot changes inside the loops below; $s = serviceDefaults; $d = deploymentDefaults; $name = the deployment's name */ -}}
  {{- $root := .root -}}
  {{- $s := .root.Values.serviceDefaults -}}
  {{- $d := .root.Values.deploymentDefaults -}}
  {{- $name := .name -}}
  {{- /* $entries = the deployment's own services list if it has the key (so [] means none), else deploymentDefaults.services */ -}}
  {{- $entries := $d.services | default list -}}

  {{- /* take the deployment's own list if it sets the key */ -}}
  {{- if hasKey .cfg "services" -}}
    {{- $entries = .cfg.services | default list -}}
  {{- end -}}

  {{- /* sshd on: add its own Service, built from sshd.service, with one port to sshd's port inside the pod */ -}}
  {{- if .sshd.enabled -}}
    {{- $sv := .sshd.service | default dict -}}
    {{- $sshdEntry := dict "name" ($sv.name | default "ssh") "ports" (list (dict "name" ($sv.portName | default "ssh") "port" ($sv.port | default 22) "containerPort" .sshd.port "protocol" "TCP")) -}}

    {{- /* the Service-wide settings, only where sshd.service sets them (hasKey, so externalIPs: [] counts) */ -}}
    {{- range $k := list "type" "externalIPs" "serviceName" -}}

      {{- /* copy the setting if it's there */ -}}
      {{- if hasKey $sv $k -}}
        {{- $_ := set $sshdEntry $k (get $sv $k) -}}
      {{- end -}}
    {{- end -}}
    {{- $entries = append $entries $sshdEntry -}}
  {{- end -}}
  {{- /* $out = the worked-out Services; $short = short names used so far in this deployment */ -}}
  {{- $out := list -}}
  {{- $short := list -}}

  {{- /* each Service */ -}}
  {{- range $e := $entries -}}

    {{- /* a Service needs a name and ports, so it must be a map */ -}}
    {{- if not (kindIs "map" $e) -}}
      {{- fail (printf "deployment %q: each services entry must be a map with a name and ports, not %v" $name $e) -}}
    {{- end -}}

    {{- /* its name: text, lowercase letters, digits and '-' */ -}}
    {{- if or (not (kindIs "string" $e.name)) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString $e.name))) -}}
      {{- fail (printf "deployment %q: a services entry needs a name of lowercase letters, digits and '-' (quoted if YAML might read it as true/false), not %v" $name $e.name) -}}
    {{- end -}}

    {{- /* two Services of one deployment can't share a name (sshd's is "ssh" unless sshd.service.name says otherwise) */ -}}
    {{- if has $e.name $short -}}
      {{- fail (printf "deployment %q: two Services are named %q; rename one (sshd's Service is named by sshd.service.name, default ssh)" $name $e.name) -}}
    {{- end -}}
    {{- $short = append $short $e.name -}}

    {{- /* at least one port */ -}}
    {{- if not $e.ports -}}
      {{- fail (printf "deployment %q, Service %q: needs at least one entry in ports" $name $e.name) -}}
    {{- end -}}
    {{- /* $ports = its worked-out ports; $portNames = their names so far */ -}}
    {{- $ports := list -}}
    {{- $portNames := list -}}
    {{- /* (number/protocol) pairs seen so far, to reject a repeated pair within this Service */ -}}
    {{- $portKeys := list -}}

    {{- /* each port */ -}}
    {{- range $p := $e.ports -}}

      {{- /* a port is a map {name, port, containerPort, protocol} */ -}}
      {{- if not (kindIs "map" $p) -}}
        {{- fail (printf "deployment %q, Service %q: each port must be a map {name, port}, not %v" $name $e.name $p) -}}
      {{- end -}}

      {{- /* port names: up to 15 characters, lowercase letters, digits and '-', with at least one letter (Kubernetes' rule) */ -}}
      {{- if or (not (kindIs "string" $p.name)) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString $p.name))) (not (regexMatch "[a-z]" (toString $p.name))) (contains "--" (toString $p.name)) (gt (len (toString $p.name)) 15) -}}
        {{- fail (printf "deployment %q, Service %q: port name %v must be up to 15 lowercase letters, digits and '-', with at least one letter and no consecutive '--' (Kubernetes' IANA_SVC_NAME rule)" $name $e.name $p.name) -}}
      {{- end -}}

      {{- /* names are unique within a Service */ -}}
      {{- if has $p.name $portNames -}}
        {{- fail (printf "deployment %q, Service %q: two ports are named %q" $name $e.name $p.name) -}}
      {{- end -}}
      {{- $portNames = append $portNames $p.name -}}

      {{- /* the port clients connect to: 1 to 65535 */ -}}
      {{- if or (lt (int $p.port) 1) (gt (int $p.port) 65535) -}}
        {{- fail (printf "deployment %q, Service %q, port %q: port must be a number from 1 to 65535, not %v" $name $e.name $p.name $p.port) -}}
      {{- end -}}
      {{- /* containerPort (what the app listens on; defaults to the service port) must be 1-65535 too */ -}}
      {{- $cport := int ($p.containerPort | default $p.port) -}}
      {{- if or (lt $cport 1) (gt $cport 65535) -}}
        {{- fail (printf "deployment %q, Service %q, port %q: containerPort must be a number from 1 to 65535, not %v" $name $e.name $p.name ($p.containerPort | default $p.port)) -}}
      {{- end -}}
      {{- /* the protocol: the port's own, else serviceDefaults.protocol, else TCP */ -}}
      {{- $proto := $p.protocol | default $s.protocol | default "TCP" -}}

      {{- /* the (number, protocol) pair must be unique within a Service: Kubernetes allows the same
             number on two protocols (e.g. TCP and UDP on 53) but rejects a repeat of the pair */ -}}
      {{- $portKey := printf "%d/%s" (int $p.port) $proto -}}
      {{- if has $portKey $portKeys -}}
        {{- fail (printf "deployment %q, Service %q: port %q reuses number/protocol %s already used by another port; give each a distinct number or protocol" $name $e.name $p.name $portKey) -}}
      {{- end -}}
      {{- $portKeys = append $portKeys $portKey -}}

      {{- /* containerPort: what the app listens on, default the same as port */ -}}
      {{- $ports = append $ports (dict "name" $p.name "port" (int $p.port) "containerPort" (int ($p.containerPort | default $p.port)) "protocol" $proto) -}}
    {{- end -}}
    {{- /* fullName = serviceName or serviceDefaults.name, with {release}, {deployment}, {service} and {namespace} filled in, cut to 63 characters */ -}}
    {{- $full := $e.serviceName | default $s.name | default (printf "{release}%s{deployment}-{service}" (include "workshops.nameSep" $root)) -}}
    {{- $full = include "workshops.boundedName" (dict "name" ($full | replace "{release}" $root.Release.Name | replace "{deployment}" $name | replace "{service}" $e.name | replace "{namespace}" $root.Release.Namespace) "max" 63 "what" "Service") -}}
    {{- /* externalIPs: the entry's if it has the key (so [] means none), else serviceDefaults' */ -}}
    {{- $ext := $s.externalIPs | default list -}}

    {{- /* take the entry's own list if it sets the key */ -}}
    {{- if hasKey $e "externalIPs" -}}
      {{- $ext = $e.externalIPs | default list -}}
    {{- end -}}
    {{- $out = append $out (dict "name" $e.name "fullName" $full "type" ($e.type | default $s.type | default "ClusterIP") "externalIPs" $ext "ports" $ports) -}}
  {{- end -}}
  {{- toJson (dict "list" $out) -}}
{{- end -}}

{{- /*
  sshd's start script (README "sshd start-up check"): in root mode it creates /run/sshd, then it asks
  sshd which settings it will really use (sshd -T) and stops with a clear message if any differs from
  what the chart generated, so a config file from the image can't quietly override them. Settings that
  sshd.extraConfig sets are not checked, since those are chosen on purpose. Called with the settings
  from workshops.sshd.
*/}}
{{- define "workshops.sshdStart" -}}
  {{- /* $s = the settings; $skip = the settings extraConfig sets (each line's first word, lowercased), which aren't checked */ -}}
  {{- $s := . -}}
  {{- $skip := list -}}

  {{- /* each extraConfig line that sets something */ -}}
  {{- range $line := splitList "\n" ($s.extraConfig | default "") -}}
    {{- $t := trim $line -}}

    {{- /* skip blank lines and comments */ -}}
    {{- if and $t (not (hasPrefix "#" $t)) -}}
      {{- $skip = append $skip (lower (first (splitList " " (replace "\t" " " $t)))) -}}
    {{- end -}}
  {{- end -}}
  {{- /* $rootLogin = root may log in (root mode with root keys); sshd -T may print prohibit-password as its older name, without-password */ -}}
  {{- $rootLogin := and $s.root (gt (len ($s.rootAuthorizedKeys | default list)) 0) -}}
# sshd start script, generated by the workshops chart (README "sshd start-up check")
set -e

  {{- /* root mode: a root sshd, and sshd -T run as root, refuse to start without /run/sshd */ -}}
  {{- if $s.root }}
mkdir -p /run/sshd && chmod 0755 /run/sshd
  {{- end }}

fail() {
  echo "sshd config check failed: $1" >&2
  echo "  The chart's sshd settings are in /etc/ssh/sshd_config.d/00-k8s.conf. Check that the image's /etc/ssh/sshd_config has an Include line for sshd_config.d, placed before its own settings, and check the other files in /etc/ssh/sshd_config.d. README \"sshd start-up check\"." >&2
  exit 1
}

# the settings sshd will really use, after reading every config file (fails on a config error, or when no usable host key is found, which is what happens when 00-k8s.conf isn't read at all)
cfg=$(/usr/sbin/sshd -T 2>&1) || fail "sshd -T reported an error: $cfg"

# want <setting> <value> [<same value, older name>]: a setting this sshd doesn't report (older versions name some differently) is skipped
want() {
  key=$1; shift
  got=$(printf '%s\n' "$cfg" | sed -n "s/^$key //p" | head -n 1)
  if [ -z "$got" ]; then echo "sshd config check: this sshd doesn't report $key; not checked"; return 0; fi
  for v in "$@"; do [ "$got" = "$v" ] && return 0; done
  fail "$key is '$got', but the chart set '$1'"
}

  {{- /* port: exactly the chart's port; Port lines add up, so the image's own Port would make sshd listen there as well */ -}}
  {{- if not (has "port" $skip) }}

ports=$(printf '%s\n' "$cfg" | sed -n 's/^port //p' | tr '\n' ' ')
[ "$ports" = "{{ $s.port }} " ] || fail "sshd would listen on port(s) $ports, but the chart set only {{ $s.port }}"
  {{- end }}

  {{- /* the host key: the chart's must be among sshd's host keys (HostKey lines add up too, so others may be listed) */ -}}
  {{- if not (has "hostkey" $skip) }}
printf '%s\n' "$cfg" | grep -qxF "hostkey /etc/ssh/host_keys/ssh_host_ed25519_key" || fail "the chart's host key /etc/ssh/host_keys/ssh_host_ed25519_key isn't among sshd's host keys"
  {{- end }}

  {{- /* each other setting the chart writes, unless extraConfig sets it */ -}}
  {{- range $w := list (list "usepam" "no") (list "passwordauthentication" "no") (list "kbdinteractiveauthentication" "no") (list "authorizedkeysfile" "/etc/ssh/authorized_keys/%u") (list "pidfile" "/tmp/sshd.pid") (ternary (list "permitrootlogin" "prohibit-password" "without-password") (list "permitrootlogin" "no") $rootLogin) }}

    {{- /* skipped when extraConfig sets it */ -}}
    {{- if not (has (first $w) $skip) }}
want {{ join " " $w }}
    {{- end }}
  {{- end }}

echo "sshd config check passed"
exec /usr/sbin/sshd -D -e
{{- end -}}

{{- /*
  workshops.egressRules: the egress list-items for one Cilium egress policy, shared by the
  per-deployment policies and the per-PVC init-Job policies (network-policy.yaml). The caller writes
  the `egress:` key; this renders only its list items, indented 4, starting with the deny-all floor.

  Always emits an empty rule (- {}) FIRST, so the selected pod is in Cilium default-deny egress; the
  allows that are switched on union on top. CILIUM-SPECIFIC, and the exact trap to avoid: here "- {}"
  DENIES all egress (an empty EgressRule names no destination). In a plain Kubernetes NetworkPolicy
  the SAME "- {}" means ALLOW all, and "egress: []" means deny all -- the opposite of Cilium -- so
  never carry this form across policy kinds. Refs: Cilium deny-all-egress example
  https://docs.cilium.io/en/stable/security/policy/layer3/ ; k8s NetworkPolicy
  https://kubernetes.io/docs/reference/kubernetes-api/networking/network-policy-v1/

  Input dict:
    root          -- $ (for .Release.Name / .Release.Namespace in a deployment-form target)
    what          -- label for error messages, e.g. `deployment "foo"` or `pvc "home" init`
    egress        -- the resolved egress block, three concentric pod-to-pod scopes plus dns/internet:
                     {dns: bool, internet: bool,
                      currentRelease:   false|true|list of {deployment: NAME},
                      currentNamespace: false|true|list of {matchLabels: {...}},
                      cluster:          false|true|list of {namespace: NS}|{matchLabels: {...}}}
    deployNames   -- list of this release's deployment names, to validate a currentRelease deployment target
    dnsNs         -- namespace of the cluster DNS (networkPolicy.dns.namespace)
    dnsLabels     -- matchLabels of the cluster DNS (networkPolicy.dns.matchLabels)
*/}}
{{- /*
  workshops.egressPorts: render a `toPorts:` block (at the egress-rule item level, a sibling of
  toEndpoints/toServices/toEntities) from a target's optional `ports` list. An empty or absent list
  renders NOTHING -- i.e. all ports and all protocols on the target. Each list item is a port NUMBER
  (1-65535), a NAMED port string (resolved against the backend pods' CONTAINER port names -- NOT a
  Service's port name), or a map {port, protocol}; protocol defaults to TCP and may be TCP/UDP/SCTP.
  Call with: ports (the list, may be nil/empty), what (label for errors).
*/}}
{{- define "workshops.egressPorts" -}}
  {{- $ports := .ports -}}
  {{- $what := .what -}}
  {{- if $ports -}}
    {{- if not (kindIs "slice" $ports) -}}
      {{- fail (printf "%s: ports must be a list of numbers, named ports, or {port, protocol} maps, not %v" $what $ports) -}}
    {{- end }}
      toPorts:
        - ports:
      {{- range $p := $ports }}
        {{- $port := $p -}}
        {{- $proto := "TCP" -}}
        {{- if kindIs "map" $p -}}
          {{- if not (hasKey $p "port") -}}{{- fail (printf "%s: a ports map needs a port key, got %v" $what $p) -}}{{- end -}}
          {{- $port = $p.port -}}
          {{- $proto = $p.protocol | default "TCP" -}}
        {{- end -}}
        {{- if not (has (upper (toString $proto)) (list "TCP" "UDP" "SCTP")) -}}
          {{- fail (printf "%s: port protocol %q must be TCP, UDP, or SCTP" $what (toString $proto)) -}}
        {{- end -}}
        {{- /* reject a YAML bool: an unquoted true/yes/on reaches us as a bool, and int(true)=1 would
               otherwise pass the range check and render port: "true" */ -}}
        {{- if kindIs "bool" $port -}}
          {{- fail (printf "%s: a port must be a number (1-65535) or a named string, not the boolean %v" $what $port) -}}
        {{- else if kindIs "string" $port -}}
          {{- if not (toString $port) -}}{{- fail (printf "%s: a named port must not be empty" $what) -}}{{- end -}}
        {{- else if or (lt (int $port) 1) (gt (int $port) 65535) -}}
          {{- fail (printf "%s: port %v must be 1-65535 (or a named container-port string)" $what $port) -}}
        {{- end }}
            - port: {{ toString $port | quote }}
              protocol: {{ upper (toString $proto) }}
      {{- end }}
  {{- end -}}
{{- end -}}

{{- define "workshops.egressRules" -}}
  {{- $root := .root -}}
  {{- $what := .what -}}
  {{- $egress := .egress -}}
  {{- $dns := $egress.dns -}}
  {{- $internet := $egress.internet -}}
  {{- $cluster := $egress.cluster -}}
  {{- $currentRelease := $egress.currentRelease | default false -}}
  {{- $currentNamespace := $egress.currentNamespace | default false -}}
  {{- /* kube-apiserver has a hyphen, so read it with index (Go templates can't do .kube-apiserver) */ -}}
  {{- $kubeApiserver := index $egress "kube-apiserver" | default false -}}
  {{- $services := $egress.services | default list -}}
  {{- $deployNames := .deployNames -}}
  {{- $dnsNs := .dnsNs -}}
  {{- $dnsLabels := .dnsLabels -}}
  {{- $apiserverPort := .apiserverPort -}}
  {{- /* egress.dns and egress.internet must be real booleans: a non-bool (e.g. the quoted string
         "false") would be truthy and silently leave the switch ON (fail-open), and an explicit null
         would silently turn it off. Fail clearly instead. (egress.cluster's bool|slice type is checked
         next.) */ -}}
  {{- if not (kindIs "bool" $dns) -}}
    {{- fail (printf "%s: egress.dns must be true or false, not %v" $what $dns) -}}
  {{- end -}}
  {{- if not (kindIs "bool" $internet) -}}
    {{- fail (printf "%s: egress.internet must be true or false, not %v" $what $internet) -}}
  {{- end -}}
  {{- /* egress.cluster is false | true | a list of targets; fail early on any other type (its list
         items are validated where they render below) */ -}}
  {{- if not (or (kindIs "bool" $cluster) (kindIs "slice" $cluster)) -}}
    {{- fail (printf "%s: egress.cluster must be false, true, or a list of targets, not %v" $what $cluster) -}}
  {{- end -}}
  {{- /* currentRelease and currentNamespace share cluster's bool|list shape */ -}}
  {{- if not (or (kindIs "bool" $currentRelease) (kindIs "slice" $currentRelease)) -}}
    {{- fail (printf "%s: egress.currentRelease must be false, true, or a list of targets, not %v" $what $currentRelease) -}}
  {{- end -}}
  {{- if not (or (kindIs "bool" $currentNamespace) (kindIs "slice" $currentNamespace)) -}}
    {{- fail (printf "%s: egress.currentNamespace must be false, true, or a list of targets, not %v" $what $currentNamespace) -}}
  {{- end -}}
  {{- /* kube-apiserver is a plain bool; services is a list of Service targets (never a bool) */ -}}
  {{- if not (kindIs "bool" $kubeApiserver) -}}
    {{- fail (printf "%s: egress.kube-apiserver must be true or false, not %v" $what $kubeApiserver) -}}
  {{- end -}}
  {{- /* check the RAW value with hasKey, not "| default list": a falsy non-list (services: false / 0)
         would be swallowed to an empty list by default and silently accepted, so catch it here --
         matching the block-level egress-not-a-map guards */ -}}
  {{- if and (hasKey $egress "services") (not (kindIs "slice" $egress.services)) -}}
    {{- fail (printf "%s: egress.services must be a list of {name|serviceLabels, namespace, ports} targets -- not true/false (use cluster: true for all in-cluster pods); got %v" $what $egress.services) -}}
  {{- end }}
    # deny-all floor: in Cilium "- {}" denies all egress (a plain k8s NetworkPolicy would ALLOW-all here). README "Network egress".
    - {}
    {{- if $dns }}
    {{- /* DNS to the cluster DNS on 53, so names resolve. Target is networkPolicy.dns (namespace +
           matchLabels), defaulting to kube-dns in kube-system. */}}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ $dnsNs | quote }}
            {{- range $k, $v := $dnsLabels }}
            {{ $k }}: {{ $v | quote }}
            {{- end }}
      toPorts:
        - ports:
            - port: "53"
              protocol: UDP
            - port: "53"
              protocol: TCP
    {{- end }}
    {{- if $internet }}
    {{- /* the outside world (the internet) */}}
    - toEntities:
        - world
    {{- end }}
    {{- /* currentRelease: this release's own pods -- the "sub-namespace". bool true -> all of them;
           a list -> only {deployment: NAME} targets of this release. */}}
    {{- if kindIs "bool" $currentRelease }}
      {{- if $currentRelease }}
    {{- /* currentRelease: true -> every pod of this release (its instance label, in its namespace) */}}
    - toEndpoints:
        - matchLabels:
            app.kubernetes.io/instance: {{ $root.Release.Name | quote }}
            k8s:io.kubernetes.pod.namespace: {{ $root.Release.Namespace | quote }}
      {{- end }}
    {{- else }}
      {{- range $t := $currentRelease }}
        {{- if not (kindIs "map" $t) }}
          {{- fail (printf "%s: each egress.currentRelease list item must be a map {deployment: NAME, ports: [...]}, not %v" $what $t) }}
        {{- end }}
        {{- if not (hasKey $t "deployment") }}
          {{- fail (printf "%s: each egress.currentRelease list item needs a deployment key (currentRelease selects this release's deployments; use currentNamespace or cluster for other targets); got %v" $what $t) }}
        {{- end }}
        {{- /* only deployment and ports are allowed; a stray key (e.g. matchLabels, namespace) would be
               silently dropped and broaden the selector, so reject it */}}
        {{- range $k, $v := $t }}
          {{- if not (has $k (list "deployment" "ports")) }}
            {{- fail (printf "%s: egress.currentRelease item has an unexpected key %q; only deployment and ports are allowed" $what $k) }}
          {{- end }}
        {{- end }}
        {{- /* the target must name a deployment in this release; a typo would select nothing */}}
        {{- if not (has $t.deployment $deployNames) }}
          {{- fail (printf "%s: egress.currentRelease target deployment %q is not defined in .Values.deployments" $what $t.deployment) }}
        {{- end }}
    {{- /* A network policy selects pods only by their LABELS, never by the Deployment's (owning
           resource's) name -- so match the labels the chart stamps on this release's pods:
           app.kubernetes.io/name = the deployment name, app.kubernetes.io/instance = the release,
           and the namespace label pins it to this release's namespace. */}}
    - toEndpoints:
        - matchLabels:
            app.kubernetes.io/name: {{ $t.deployment | quote }}
            app.kubernetes.io/instance: {{ $root.Release.Name | quote }}
            k8s:io.kubernetes.pod.namespace: {{ $root.Release.Namespace | quote }}
    {{- include "workshops.egressPorts" (dict "ports" $t.ports "what" $what) }}
      {{- end }}
    {{- end }}
    {{- /* currentNamespace: any pod in this release's namespace (other releases, non-chart pods too).
           bool true -> every pod in the namespace; a list -> {matchLabels} targets, same namespace. */}}
    {{- if kindIs "bool" $currentNamespace }}
      {{- if $currentNamespace }}
    {{- /* currentNamespace: true -> every pod in this release's namespace */}}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ $root.Release.Namespace | quote }}
      {{- end }}
    {{- else }}
      {{- range $t := $currentNamespace }}
        {{- if not (kindIs "map" $t) }}
          {{- fail (printf "%s: each egress.currentNamespace list item must be a map {matchLabels: {...}, ports: [...]}, not %v" $what $t) }}
        {{- end }}
        {{- if hasKey $t "deployment" }}
          {{- fail (printf "%s: egress.currentNamespace takes no deployment target; use egress.currentRelease for this release's deployments" $what) }}
        {{- end }}
        {{- /* only matchLabels and ports are allowed; a stray key would be silently dropped */}}
        {{- range $k, $v := $t }}
          {{- if not (has $k (list "matchLabels" "ports")) }}
            {{- fail (printf "%s: egress.currentNamespace item has an unexpected key %q; only matchLabels and ports are allowed" $what $k) }}
          {{- end }}
        {{- end }}
        {{- if not (hasKey $t "matchLabels") }}
          {{- fail (printf "%s: each egress.currentNamespace list item needs a matchLabels key; got %v" $what $t) }}
        {{- end }}
        {{- if not (kindIs "map" $t.matchLabels) }}
          {{- fail (printf "%s: an egress.currentNamespace matchLabels must be a map {key: value}, not %v" $what $t.matchLabels) }}
        {{- end }}
        {{- if empty $t.matchLabels }}
          {{- fail (printf "%s: an egress.currentNamespace matchLabels entry must not be empty: use egress.currentNamespace: true for every pod in the namespace" $what) }}
        {{- end }}
        {{- range $k, $v := $t.matchLabels }}
          {{- if not $k }}{{- fail (printf "%s: an egress.currentNamespace matchLabels key must not be empty" $what) }}{{- end }}
          {{- if eq $k "k8s:io.kubernetes.pod.namespace" }}{{- fail (printf "%s: egress.currentNamespace matchLabels must not set the reserved namespace label %q -- it is pinned to this release's namespace automatically; use egress.cluster with a {namespace: NS} target to reach another namespace" $what $k) }}{{- end }}
          {{- if not (kindIs "string" $v) }}{{- fail (printf "%s: egress.currentNamespace matchLabels value for %q must be a quoted string (YAML coerces unquoted numbers/booleans, e.g. 1.10 -> 1.1)" $what $k) }}{{- end }}
        {{- end }}
    {{- /* pods in THIS release's namespace carrying these labels */}}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ $root.Release.Namespace | quote }}
          {{- range $k, $v := $t.matchLabels }}
            {{ $k }}: {{ $v | quote }}
          {{- end }}
    {{- include "workshops.egressPorts" (dict "ports" $t.ports "what" $what) }}
      {{- end }}
    {{- end }}
    {{- /* cluster: cross-namespace / cluster-wide. bool true -> every in-cluster endpoint; a list ->
           {namespace: NS} (another namespace, optionally narrowed) or {matchLabels} (ANY namespace). */}}
    {{- if kindIs "bool" $cluster }}
      {{- if $cluster }}
    {{- /* cluster: true -> every in-cluster endpoint (pod-to-pod, any namespace) */}}
    - toEntities:
        - cluster
      {{- end }}
    {{- else }}
      {{- range $t := $cluster }}
        {{- if not (kindIs "map" $t) }}
          {{- fail (printf "%s: each egress.cluster list item must be a map {namespace: NS} or {matchLabels: {...}}, not %v" $what $t) }}
        {{- end }}
        {{- if hasKey $t "deployment" }}
          {{- fail (printf "%s: egress.cluster takes no deployment target; use egress.currentRelease for this release's deployments" $what) }}
        {{- end }}
        {{- /* only namespace, matchLabels and ports are allowed; a stray key would be silently dropped */}}
        {{- range $k, $v := $t }}
          {{- if not (has $k (list "namespace" "matchLabels" "ports")) }}
            {{- fail (printf "%s: egress.cluster item has an unexpected key %q; only namespace, matchLabels and ports are allowed" $what $k) }}
          {{- end }}
        {{- end }}
        {{- /* if the item carries matchLabels it must be a map of non-empty string keys to string
               values: a YAML list renders integer keys (0:, 1:), an empty key renders invalid YAML
               (`: v`), and a numeric/bool value is YAML-coerced (1.10 -> 1.1) before the template
               sees it, silently selecting the wrong pod. Reject all three, plus the reserved namespace
               label (it would render twice; use the namespace: key for that). */}}
        {{- if hasKey $t "matchLabels" }}
          {{- if not (kindIs "map" $t.matchLabels) }}
            {{- fail (printf "%s: an egress.cluster matchLabels must be a map {key: value}, not %v" $what $t.matchLabels) }}
          {{- end }}
          {{- range $k, $v := $t.matchLabels }}
            {{- if not $k }}
              {{- fail (printf "%s: an egress.cluster matchLabels key must not be empty" $what) }}
            {{- end }}
            {{- if eq $k "k8s:io.kubernetes.pod.namespace" }}
              {{- fail (printf "%s: egress.cluster matchLabels must not set the reserved namespace label %q; use a {namespace: NS} target instead (otherwise the namespace renders twice)" $what $k) }}
            {{- end }}
            {{- if not (kindIs "string" $v) }}
              {{- fail (printf "%s: egress.cluster matchLabels value for %q must be a quoted string (YAML coerces unquoted numbers/booleans, e.g. 1.10 -> 1.1)" $what $k) }}
            {{- end }}
          {{- end }}
        {{- end }}
        {{- if hasKey $t "namespace" }}
    {{- /* pods in a specific OTHER namespace, optionally narrowed by labels */}}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ $t.namespace | quote }}
          {{- range $k, $v := ($t.matchLabels | default dict) }}
            {{ $k }}: {{ $v | quote }}
          {{- end }}
    {{- include "workshops.egressPorts" (dict "ports" $t.ports "what" $what) }}
        {{- else if hasKey $t "matchLabels" }}
    {{- /* pods in ANY namespace with these labels. A namespace-less selector scopes to THIS policy's
           namespace (Cilium default), so force all-namespaces with a matchExpressions Exists on the
           namespace label -- Cilium's documented "any namespace" idiom. */}}
          {{- if empty $t.matchLabels }}
            {{- fail (printf "%s: an egress.cluster matchLabels entry must not be empty: an empty selector matches every pod in the cluster; use egress.cluster: true for that" $what) }}
          {{- end }}
    - toEndpoints:
        - matchExpressions:
            - key: "k8s:io.kubernetes.pod.namespace"
              operator: "Exists"
          matchLabels:
          {{- range $k, $v := $t.matchLabels }}
            {{ $k }}: {{ $v | quote }}
          {{- end }}
    {{- include "workshops.egressPorts" (dict "ports" $t.ports "what" $what) }}
        {{- else }}
          {{- fail (printf "%s: each egress.cluster list item needs a namespace or matchLabels key; got %v" $what $t) }}
        {{- end }}
      {{- end }}
    {{- end }}
    {{- /* kube-apiserver: the Kubernetes API server. Cilium carves the apiserver IPs out of `world`
           into their own kube-apiserver entity (toEntities: world does NOT reach it), so this needs a
           dedicated allow even when the apiserver is internet-reachable. Restricted to
           networkPolicy.apiserverPort (default 6443; empty/null/0 = any port). README "Network egress". */}}
    {{- if $kubeApiserver }}
    - toEntities:
        - kube-apiserver
      {{- if and $apiserverPort (ne (int $apiserverPort) 0) }}
      toPorts:
        - ports:
            - port: {{ toString $apiserverPort | quote }}
              protocol: TCP
      {{- end }}
    {{- end }}
    {{- /* services: toServices targets -- reach a Kubernetes Service by name or by label and Cilium
           tracks its backend pods. Narrow with ports (omit = ALL backend ports). The namespace is the
           Service's namespace (defaults to this release's). README "Network egress". */}}
    {{- range $t := $services }}
      {{- if not (kindIs "map" $t) }}
        {{- fail (printf "%s: each egress.services item must be a map {name|serviceLabels, namespace, ports}, not %v" $what $t) }}
      {{- end }}
      {{- range $k, $v := $t }}
        {{- if not (has $k (list "name" "serviceLabels" "namespace" "ports")) }}
          {{- fail (printf "%s: egress.services item has an unexpected key %q; only name, serviceLabels, namespace and ports are allowed" $what $k) }}
        {{- end }}
      {{- end }}
      {{- $hasName := hasKey $t "name" }}
      {{- $hasLabels := hasKey $t "serviceLabels" }}
      {{- if and $hasName $hasLabels }}
        {{- fail (printf "%s: an egress.services item sets both name and serviceLabels; use one -- name for a single Service, serviceLabels to match Services by label" $what) }}
      {{- end }}
      {{- if not (or $hasName $hasLabels) }}
        {{- fail (printf "%s: each egress.services item needs a name or serviceLabels key; got %v" $what $t) }}
      {{- end }}
      {{- $ns := $t.namespace | default $root.Release.Namespace }}
    - toServices:
      {{- if $hasName }}
        {{- if not (kindIs "string" $t.name) }}{{- fail (printf "%s: egress.services name must be a string, not %v" $what $t.name) }}{{- end }}
        - k8sService:
            serviceName: {{ $t.name | quote }}
            namespace: {{ $ns | quote }}
      {{- else }}
        {{- if not (kindIs "map" $t.serviceLabels) }}{{- fail (printf "%s: egress.services serviceLabels must be a map {key: value}, not %v" $what $t.serviceLabels) }}{{- end }}
        {{- if empty $t.serviceLabels }}{{- fail (printf "%s: egress.services serviceLabels must not be empty" $what) }}{{- end }}
        {{- range $k, $v := $t.serviceLabels }}
          {{- if not (kindIs "string" $v) }}{{- fail (printf "%s: egress.services serviceLabels value for %q must be a quoted string" $what $k) }}{{- end }}
        {{- end }}
        - k8sServiceSelector:
            selector:
              matchLabels:
              {{- range $k, $v := $t.serviceLabels }}
                {{ $k }}: {{ $v | quote }}
              {{- end }}
            namespace: {{ $ns | quote }}
      {{- end }}
    {{- include "workshops.egressPorts" (dict "ports" $t.ports "what" $what) }}
    {{- end }}
{{- end -}}

{{- /*
  workshops.egressPolicy: render one whole CiliumNetworkPolicy (metadata + selector + the egress
  rules), shared by the per-deployment and per-PVC-init egress policies (network-policy.yaml). Input dict:
    root        -- $
    ctx         -- dict {root, name} for the name/label helpers
    policyName  -- the metadata.name to length-check (e.g. <release>--<name>-egress)
    nameWhat    -- label for the boundedName length error (e.g. "egress policy")
    egressWhat  -- label for egressRules validation errors (e.g. `deployment "foo"`)
    egress      -- the resolved egress block {dns, internet, kube-apiserver, currentRelease, currentNamespace, cluster, services}
    component   -- optional: an extra app.kubernetes.io/component selector label (e.g. "pvc-init");
                   omit or "" to add no component label
    deployNames -- list of this release's deployment names (for egress.currentRelease deployment targets)
    dnsNs       -- namespace of the cluster DNS
    dnsLabels   -- matchLabels of the cluster DNS
    apiserverPort -- networkPolicy.apiserverPort (for egress.kube-apiserver; empty/null/0 = any port)
*/}}
{{- define "workshops.egressPolicy" -}}
  {{- $root := .root -}}
  {{- $ctx := .ctx }}
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: {{ include "workshops.boundedName" (dict "name" .policyName "max" 63 "what" .nameWhat) }}
  labels:
  {{- include "workshops.labels" $ctx | nindent 4 }}
spec:
  {{- /* the selected pods: this entity's name labels, plus an optional component marker so (e.g.) a
         deployment that happens to share a pvc's name is not caught by the pvc-init policy */}}
  endpointSelector:
    matchLabels:
  {{- include "workshops.selectorLabels" $ctx | nindent 6 }}
  {{- if .component }}
      app.kubernetes.io/component: {{ .component }}
  {{- end }}
  egress:
  {{- include "workshops.egressRules" (dict "root" $root "what" .egressWhat "egress" .egress "deployNames" .deployNames "dnsNs" .dnsNs "dnsLabels" .dnsLabels "apiserverPort" .apiserverPort) }}
{{- end -}}
