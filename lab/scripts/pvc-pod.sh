# Sourced by backup.sh and restore.sh: a root shell on one of the `build` namespace's
# volumes, since the registry's own image has no tar.
pvc_pod_delete() { kubectl -n build delete pod pvc-pod --ignore-not-found --wait >/dev/null; }

pvc_pod() { # pvc_pod CLAIM : mounts it on /pvc in pod pvc-pod
  pvc_pod_delete
  kubectl -n build apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: pvc-pod
spec:
  restartPolicy: Never
  terminationGracePeriodSeconds: 0
  containers:
    - name: sh
      image: busybox:1.37
      command: [sleep, "3600"]
      volumeMounts: [{ name: pvc, mountPath: /pvc }]
  volumes:
    - name: pvc
      persistentVolumeClaim: { claimName: $1 }
YAML
  kubectl -n build wait --for=condition=Ready pod/pvc-pod --timeout=180s >/dev/null
}
