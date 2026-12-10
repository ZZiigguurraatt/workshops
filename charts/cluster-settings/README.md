# cluster-settings

> **⚠️ DRAFT — USE AT YOUR OWN RISK.** This chart is a work in progress and unverified.

Cluster-wide things for the [workshops](../../README.md) chart, in a chart of their own,
installed once by someone with cluster-admin rights:

- a **deletion-protection policy**: Kubernetes refuses to delete any namespace,
  PVC or PV labeled `workshops/protect: "true"`, whoever tries and with whatever
  tool;
- **namespaces**, owned by this chart, carrying that label and optional Pod
  Security labels;
- **StorageClasses**, for example a copy of your Piraeus class that keeps data
  when a PVC is deleted.

It's separate from `workshops` because these things belong to the whole cluster,
not to one release: uninstalling or upgrading `workshops` never touches them, and
several `workshops` releases can share them. It's also the place for other
cluster-wide things (see [Adding other cluster-wide things](#adding-other-cluster-wide-things)).

`values.yaml` is the reference for every setting. Setting names aren't checked:
a misspelled setting is ignored and its default used, so check the result with
`helm template` before installing.

## Contents

- [Layout](#layout)
- [Installing](#installing)
- [Deletion protection](#deletion-protection)
- [Namespaces](#namespaces)
  - [Taking over an existing namespace](#taking-over-an-existing-namespace)
- [StorageClasses](#storageclasses)
- [Uninstalling](#uninstalling)
- [When protection can be removed or overridden](#when-protection-can-be-removed-or-overridden)
- [Adding other cluster-wide things](#adding-other-cluster-wide-things)

## Layout

```
cluster-settings/
├── Chart.yaml
├── values.yaml                 settings, defaults and commented examples
├── README.md
└── templates/
    ├── _helpers.tpl            shared snippets (labels, the keep annotation)
    ├── deletion-protection.yaml  the admission policy and its binding
    ├── namespaces.yaml         Namespaces
    └── storageclass.yaml       StorageClasses
```

## Installing

Needs Kubernetes 1.30 or newer (`kubectl version`, "Server Version") and
cluster-admin rights. Install it once, before `workshops`. The release record is
kept in the namespace you install into; a dedicated `cluster-settings` namespace
keeps it out of the system namespaces, and `--create-namespace` creates it
(`kube-system` also works, and is never deleted):

```sh
helm template cluster-settings ./charts/cluster-settings -n cluster-settings -f cluster-values.yaml   # check first
helm upgrade --install cluster-settings ./charts/cluster-settings -n cluster-settings --create-namespace -f cluster-values.yaml
```

`cluster-values.yaml` only needs what differs from `values.yaml`, typically
your namespaces:

```yaml
namespaces:
  - new-yankee-workshop
```

If that namespace already exists, take it over first (see
[Taking over an existing namespace](#taking-over-an-existing-namespace)).
Then install `workshops` into it as usual, without `--create-namespace`.

## Deletion protection

With `deletionProtection.enabled: true` (the default), the chart creates an
admission policy and its binding. Kubernetes then checks every delete of a
namespace, PVC or PV, and refuses it if the object has the label
`workshops/protect: "true"`:

```
$ kubectl delete pvc new-yankee-workshop--home
Error from server (Forbidden): ... protected: remove the workshops/protect label before deleting
```

What gets the label:

- `workshops` labels its PVCs (and local-path PVs) by default: its
  `pvcDefaults.protect`;
- this chart labels the namespaces it owns by default:
  `namespaceDefaults.protect`.

Deleting a namespace deletes everything in it, so protecting the namespace is
what stops one command from taking all the PVCs with it.

The protected kinds are `deletionProtection.resourceRules` — one admission rule
per API group, defaulting to the core group (`apiGroups: [""]`): namespaces,
PVCs and PVs. Add a rule with its own `apiGroups`/`apiVersions` to protect kinds
in other groups, e.g. `apps/v1` StatefulSets.

**Test it once** on something unimportant:

```sh
kubectl create namespace protect-test
kubectl label namespace protect-test workshops/protect=true
kubectl delete namespace protect-test          # should be refused
kubectl label namespace protect-test workshops/protect-
kubectl delete namespace protect-test          # now allowed
```

**Deleting something protected on purpose.** Remove the label, then delete:

- a PVC: set `protect: false` on it in workshops' values, `helm upgrade` that
  release, then `kubectl delete pvc …` (workshops README "Protecting PVCs from
  deletion");
- a namespace: set `protect: false` on it here, `helm upgrade` this chart, then
  `kubectl delete namespace …`.

`kubectl label <kind> <name> workshops/protect-` (note the trailing `-`) also
removes the label right away, but the owning chart puts it back on its next
`helm upgrade`, so delete before upgrading again.

The label key is `deletionProtection.label`. If you change it, change it in
the workshops chart too, which always uses `workshops/protect`.

## Namespaces

Each entry in `namespaces` becomes a Namespace owned by this chart:

```yaml
namespaces:
  - new-yankee-workshop                         # all namespaceDefaults
  - name: shared
    protect: false                 # not protected
    podSecurity:
      enforce: baseline            # refuse pods that break the baseline rules
      warn: restricted             # only warn about the restricted rules
    labels: {team: infra}
```

`podSecurity` sets Kubernetes' Pod Security labels
(`pod-security.kubernetes.io/<mode>: <level>`), with `enforce`, `warn` and
`audit` as modes and `privileged`, `baseline` and `restricted` as levels. See
workshops README "Pod Security and the restricted switch" for what they mean.

### Taking over an existing namespace

Helm only manages objects it created, or ones marked as handed over to it. A
namespace that already exists, such as the one workshops is installed in, must be
marked once, or `helm install` fails with "exists and cannot be imported into
the current release":

```sh
kubectl label namespace new-yankee-workshop app.kubernetes.io/managed-by=Helm
kubectl annotate namespace new-yankee-workshop \
  meta.helm.sh/release-name=cluster-settings \
  meta.helm.sh/release-namespace=cluster-settings
```

Use your namespace's name, and this chart's release name and namespace. Nothing
in the namespace changes: the workshops release and everything else in it keep
running.

## StorageClasses

A StorageClass decides how a PVC's volume is created, including its
**reclaim policy**: what happens to the data when the PVC is deleted.
`Retain` keeps the volume and its data; `Delete` removes them. Many classes,
Piraeus ones included, use `Delete`. (Workshops README "Keeping data: reclaim
policy" covers the whole picture, including volumes that already exist.)

A PVC can't choose a reclaim policy itself, so this chart can create a class of
your own: a copy of your Piraeus class with only the reclaim policy changed.

```yaml
storageClasses:
  - name: piraeus-retain
    provisioner: linstor.csi.linbit.com      # copy from your existing class
    parameters:                              # copy from your existing class
      linstor.csi.linbit.com/storagePool: pool1
      linstor.csi.linbit.com/placementCount: "2"
    # reclaimPolicy: Retain                  # the default, from storageClassDefaults
```

Copy `provisioner`, `parameters` and anything else from your current class
(`kubectl get storageclass <class> -o yaml`). `storageClassDefaults` supplies
`reclaimPolicy: Retain`, `volumeBindingMode: WaitForFirstConsumer` and
`allowVolumeExpansion: true` unless an entry sets its own. Parameter values are
turned into text, as Kubernetes requires, so an unquoted `2` is fine.

The workshops chart's PVCs then use it by name, in that chart's values:

```yaml
pvcDefaults:
  storageClassName: piraeus-retain
```

Things to know:

- **One class, shared.** A StorageClass belongs to the whole cluster, so it's
  named exactly as written, and every `workshops` release can use it. That's why
  it lives here rather than in `workshops`, where only one release could own it.
- **Can't be changed.** Kubernetes doesn't allow a StorageClass's settings to be
  updated, so changing an entry later makes `helm upgrade` fail. Delete the
  class with `kubectl delete storageclass <name>` (existing volumes aren't
  affected), then run `helm upgrade` to create it again.
- **Only new volumes.** A volume's reclaim policy is copied from its class when
  it's created; existing volumes keep theirs. An existing PVC also can't switch
  to another class.
- **Uninstall** leaves the classes in place (`keep`), like everything else this
  chart creates.

## Uninstalling

With `keep: true` (the default), Helm never deletes what this chart created:

- `helm uninstall cluster-settings` removes only Helm's record of the release.
  The policy, its binding, the namespaces and StorageClasses stay, so **protection keeps
  working** after an uninstall;
- removing an entry from `namespaces` and running `helm upgrade` leaves that
  namespace in place too.

Helm can't refuse an uninstall, but with `keep` an accidental one changes
nothing. Reinstalling with the same release name and namespace takes the kept
objects back.

To remove the protection on purpose:

```sh
kubectl delete validatingadmissionpolicybinding workshops-deletion-protection
kubectl delete validatingadmissionpolicy workshops-deletion-protection
```

With `keep: false`, uninstalling deletes the policy and binding, ending the
protection, and deletes the chart's namespaces, **with everything in them**
(unless a namespace is protected, in which case the policy, still in place at
that moment, may refuse and make the uninstall fail). Leave `keep` on.

## When protection can be removed or overridden

| What | Namespace labels (this chart) | PVC labels (workshops) | The policy |
|---|---|---|---|
| `protect: false` in the owning chart's values, then `helm upgrade` | removed (the intended way) | removed (the intended way) | none |
| `kubectl label … workshops/protect-` | removed until that chart's next `helm upgrade`, which puts it back | the same | none |
| `helm upgrade --force` | kept: they're part of what the chart renders. Labels added by hand to chart objects are lost. | the same | kept |
| `helm rollback` to a revision from before the label existed | removed | removed | removed, if rolled back to before the policy existed |
| `helm uninstall` of this chart | kept (`keep`) | not affected | kept (`keep`) |
| `helm uninstall` of workshops | not affected | kept (PVCs are kept) | not affected |
| `deletionProtection.enabled: false`, then `helm upgrade` | kept, but do nothing | kept, but do nothing | deleted, unless `keep` is on; with `keep` it stays, unmanaged |
| `kubectl delete` of the policy or binding | kept, but do nothing | kept, but do nothing | gone |

**Table 1 — What can remove or override the protection, and the effect on each
piece.**

The policy protects against accidents, not against a cluster admin who removes
it on purpose. Kubernetes doesn't let a policy protect the admission policy
objects themselves, to avoid locking a cluster out of its own configuration.

## Adding other cluster-wide things

Anything that belongs to the whole cluster rather than one namespace fits here:
StorageClasses, other admission policies, ClusterRoles, PriorityClasses. Add a
template under `templates/`, give its objects the chart's labels and the keep
annotation (see `deletion-protection.yaml`), and document its settings in
`values.yaml`.
