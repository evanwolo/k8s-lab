# Kubernetes security lab

Students and instructors follow the same [runbook](./RUNBOOK.md) to explore containers, Kubernetes reconciliation and networking, persistent PostgreSQL storage, workload hardening, and enforced NetworkPolicy.

Use Bash on Linux, macOS, or Windows through WSL2, with a local Docker Linux engine. The runbook includes installation, prerequisites, checkpoints, discussion prompts, troubleshooting, and scoped cleanup. VS Code/Runme is optional; Windows notebook execution must run in WSL.

Start with section 0, then run the numbered cells individually. [lab.sh](./lab.sh) prepares a pinned kind/Calico cluster and keeps Kubernetes commands in an isolated kubeconfig. The two web patch files extend the baseline instead of duplicating complete Deployments; follow the sequence rather than applying the whole [k8s/](./k8s) directory.

To rehearse on a clean lab, run `bash tests/runbook.sh`. This executes the actual Bash cells from the runbook and stops at failures; it leaves the final state for inspection. Cleanup is a separate, explicit `bash lab.sh cleanup` command and deletes the lab's database data.

See [VALIDATION.md](./VALIDATION.md) for measured verification and platform limits.
