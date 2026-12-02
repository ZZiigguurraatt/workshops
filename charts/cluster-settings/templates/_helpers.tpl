{{- /*
  _helpers.tpl: reusable named snippets ("templates") called with include.
  Files starting with _ are never rendered on their own.
*/}}

{{- /* Full label set for everything this chart creates. Call with the chart's top-level context ($). */}}
{{- define "cluster-settings.labels" -}}
  {{- /* which release made it */ -}}
app.kubernetes.io/instance: {{ .Release.Name }}
  {{- /* chart name and version, e.g. cluster-settings-0.1.0 */}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
  {{- /* always "Helm"; marks the object as managed by Helm */}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- /* betterMerge2: merge the OVERRIDES map (arg 1) over the BASE map (arg 0) and
       return the result as YAML; the caller parses it back with fromYaml. Unlike
       Helm's merge, an override value WINS even when it is false, 0, "", {} or []
       -- so an entry can clear a non-empty default. Non-empty nested maps merge
       recursively; scalars, lists, and an empty map ({}) replace the base outright
       (an empty-map override clears a map default rather than no-op merging into it).
       A null override DELETES the key from the result (removes it), rather than
       setting it to null -- so a cleared field doesn't render as `key: null`.
       Copies the base internally, so the caller's inputs are never modified and no
       deepCopy is needed at the call site. Call with (list $base $overrides) and
       pipe the result through fromYaml.
       KEEP IN SYNC with workshops.betterMerge2 -- the two are the same logic; only
       the name prefix differs. */}}
{{- define "cluster-settings.betterMerge2" -}}
  {{- /* $out starts as a copy of the base (the defaults); a nil base becomes an empty map. Copying keeps the caller's base map unmodified and stops overrides leaking from one range iteration into the next. */ -}}
  {{- $out := deepCopy (index . 0) | default dict -}}
  {{- /* the override values, e.g. an entry's own fields */ -}}
  {{- $overrides := index . 1 -}}
  {{- /* the override must be a map (nil = nothing to merge). A non-map passed by mistake (e.g. a
         list, or a scalar where a map was meant) would make the range below fail with a cryptic
         "range can't iterate" error, so reject it clearly instead. */ -}}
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
      {{- $_ := set $out $k ((include "cluster-settings.betterMerge2" (list (get $out $k) $v)) | fromYaml) -}}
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

{{- /* The helm.sh/resource-policy: keep annotation, when .Values.keep is on: helm uninstall then leaves the object in place. Call with $. */}}
{{- define "cluster-settings.keepAnnotation" -}}

  {{- /* only when keep is on */ -}}
  {{- if .Values.keep -}}
helm.sh/resource-policy: keep
  {{- end -}}
{{- end -}}
