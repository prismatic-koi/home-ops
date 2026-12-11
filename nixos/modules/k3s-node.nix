# The k3s configuration of a cluster0 node. The role is a parameter: server
# (node0, node1, node2) or agent (node3).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homeOps.k3sNode;

  # CONTROLPLANE_IP in kubernetes/cluster0/flux/vars/cluster-settings.yaml: the
  # kube-vip address of the API server.
  controlPlaneIP = "10.87.42.2";

  # The only copy of the kube-vip manifest. Do not copy it into this file.
  kubeVipManifest = ../../kubernetes/cluster0/bootstrap/kube-vip/kube-vip.yaml;
in
{
  options.homeOps.k3sNode = {
    role = lib.mkOption {
      type = lib.types.enum [
        "agent"
        "server"
      ];
      description = "The k3s role of the host.";
    };

    nodeIP = lib.mkOption {
      type = lib.types.str;
      example = "10.87.42.103";
      description = "The address that k3s advertises for the node (--node-ip).";
    };
  };

  config = lib.mkMerge [
    {
      services.k3s = {
        enable = true;
        package = pkgs.k3s_1_36;
        inherit (cfg) role nodeIP;
        # Every node, also a server, joins the existing cluster through the VIP.
        # A server with etcd data starts without this address (#4367).
        serverAddr = "https://${controlPlaneIP}:6443";
        tokenFile = config.sops.secrets.k3s-token.path;
        # The label marks the OS of the node. No workload reads it. Do not
        # remove it to tidy up: a change of nodeLabel restarts k3s on each
        # server at the next switch. k3s sets it at registration, so the
        # label comes back when the Node object is deleted and the node
        # joins again.
        nodeLabel = [ "node.home-ops/os=nixos" ];
      };

      # The nodes need no IPv6 privacy addresses. The udev rule for them fails
      # on the temporary interfaces of Cilium.
      networking.tempAddresses = "disabled";

      sops.secrets.k3s-token.sopsFile = ../secrets/k3s.sops.yaml;

      # kube-controller-manager runs a CronJob with no spec.timeZone in the
      # local time of its host. The CronJobs of this cluster expect
      # Pacific/Auckland. Without this value, NixOS uses UTC.
      time.timeZone = "Pacific/Auckland";

      # The Ubuntu nodes use 65536, and the kernel default is 16384. The NixOS
      # default already sets max_user_instances and max_user_watches to 524288.
      boot.kernel.sysctl."fs.inotify.max_queued_events" = 65536;

      # Cilium network policies are the access control of this cluster. The
      # NixOS firewall blocks the host ports that Cilium documents, the kubelet
      # port, and the port of each hostNetwork pod.
      networking.firewall.enable = false;

      # Cilium runs with bpf.datapathMode netkit, which needs CONFIG_NETKIT=y.
      system.checks = [
        (pkgs.runCommand "k3s-node-kernel-netkit" { } ''
          if ! grep -qx 'CONFIG_NETKIT=y' ${config.boot.kernelPackages.kernel.configfile}; then
            echo "k3s-node: the kernel does not have CONFIG_NETKIT=y. Cilium needs it for bpf.datapathMode netkit." >&2
            exit 1
          fi
          touch $out
        '')

        # A flag that the k3s role does not define stops k3s at start (#4338).
        # This check runs `k3s <role> --help`. It fails the build if the
        # command line of the unit holds a flag that the help does not list.
        (pkgs.runCommand "k3s-node-flags" { nativeBuildInputs = [ pkgs.gnugrep ]; } ''
          cmdline=${lib.escapeShellArg config.systemd.services.k3s.serviceConfig.ExecStart}
          help=$(${config.services.k3s.package}/bin/k3s ${cfg.role} --help 2>&1) || {
            echo "k3s-node: 'k3s ${cfg.role} --help' failed." >&2
            exit 1
          }
          flags=$(printf '%s\n' "$cmdline" | grep -oE '(^|[[:space:]])--[a-z0-9-]+' | sed 's/^[[:space:]]*//' | sort -u)
          for flag in $flags; do
            # grep -q stops at the first match. With a pipe, printf then gets
            # EPIPE, and pipefail reports a defined flag as not defined.
            if ! grep -qE -e "(^|[[:space:],])$flag([[:space:],=]|$)" <<<"$help"; then
              echo "k3s-node: the flag $flag is not defined for 'k3s ${cfg.role}'. k3s stops at start with this flag." >&2
              exit 1
            fi
          done
          touch $out
        '')
      ];

      assertions = [
        {
          assertion = config.systemd.services.k3s.serviceConfig.KillMode == "process";
          message = "k3s-node: the k3s unit must have KillMode=process, so that a k3s restart does not stop the running containers.";
        }
        {
          assertion = !config.services.k3s.clusterInit;
          message = "k3s-node: do not set services.k3s.clusterInit. It starts a new etcd cluster. Every server joins the existing cluster through serverAddr.";
        }
      ];
    }

    # These flags match the k3s.io/node-args annotation of the live servers.
    # Cilium is the CNI and the network policy engine.
    (lib.mkIf (cfg.role == "server") {
      services.k3s = {
        disable = [
          "coredns"
          "traefik"
          "metrics-server"
          "servicelb"
          "gateway-api-crd"
        ];
        # Cilium runs with kubeProxyReplacement, so kube-proxy is not needed.
        # --disable-kube-proxy is a server flag. The Ubuntu servers run
        # kube-proxy until steps 5 and 6 convert them. An agent reads the
        # setting at each start from the server that answers it. While the
        # servers differ, node3 can run kube-proxy after one start and not
        # after the next. Cilium handles service traffic either way.
        extraFlags = [
          "--disable-kube-proxy"
          "--disable-cloud-controller"
          "--disable-network-policy"
          "--flannel-backend none"
          "--tls-san ${controlPlaneIP}"
        ];
      };

      # kube-vip holds the VIP. The kubelet runs it as a static pod from this
      # link, so it needs no Flux and no API server to start. The kubelet
      # follows the link. A switch to a changed manifest replaces the link,
      # and the kubelet then runs the changed pod (#4367).
      systemd.tmpfiles.settings."10-kube-vip" = {
        # systemd-tmpfiles creates these directories before the first start of
        # k3s. These are the modes that k3s gives them.
        "/var/lib/rancher/k3s/agent".d.mode = "0700";
        "/var/lib/rancher/k3s/agent/pod-manifests".d.mode = "0750";
        "/var/lib/rancher/k3s/agent/pod-manifests/kube-vip.yaml"."L+".argument = "${kubeVipManifest}";
      };
    })
  ];
}
