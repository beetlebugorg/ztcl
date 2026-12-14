<!-- area: Modules -->
- **The kernel of the guest of `ztcl::vm` has cgroup v2 and Landlock**, so `thread::create -isolation process` can run in a guest. A KVM test checks the controllers, the limits of a child cgroup, and Landlock. It reaches users with the next guest image release (#1315).
