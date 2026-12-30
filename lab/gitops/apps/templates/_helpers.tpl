{{/* The Lab Repo as Argo CD clones it. Forgejo's push webhook names repos by
this external URL, so Applications must use it too for the webhook to match. */}}
{{- define "apps.labRepoURL" -}}
http://git.{{ required "domain" .Values.domain }}/{{ .Values.labRepo }}.git
{{- end }}

{{/* Shared by every Application: the Lab Repo is the only way to change the
Cluster, so drift is reverted (selfHeal) and removed files are deleted (prune). */}}
{{- define "apps.syncPolicy" -}}
syncPolicy:
  automated:
    prune: true
    selfHeal: true
  syncOptions:
    - CreateNamespace=true
    # Client-side apply stores each manifest in an annotation capped at 256 KiB,
    # which the OTel Demo's agent-fixtures ConfigMap exceeds.
    - ServerSideApply=true
  retry:
    limit: 10
    backoff:
      duration: 10s
      factor: 2
      maxDuration: 3m
{{- end }}
