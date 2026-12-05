# The k3s configuration of a cluster0 node. The role is a parameter: server
# (node0, node1, node2) or agent (node3).
#
# CAUTION: Do not deploy a host with the server role. The server role sets
# neither services.k3s.clusterInit nor services.k3s.serverAddr. On a new host,
# k3s then starts a new cluster. Step 5 of #3760 selects one of the two.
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
        tokenFile = config.sops.secrets.k3s-token.path;
        # The system-upgrade-controller plans skip a node with this label
        # (#4313). k3s sets it at registration, so the label comes back when
        # the Node object is deleted and the node joins again.
        nodeLabel = [ "node.home-ops/os=nixos" ];
        # Cilium runs with kubeProxyReplacement, so kube-proxy is not needed.
        # The Ubuntu servers still run kube-proxy until steps 5 and 6 of #3760
        # convert them. A mixed state is safe: Cilium handles service traffic
        # on every node.
        extraFlags = [ "--disable-kube-proxy" ];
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
      ];

      assertions = [
        {
          assertion = config.systemd.services.k3s.serviceConfig.KillMode == "process";
          message = "k3s-node: the k3s unit must have KillMode=process, so that a k3s restart does not stop the running containers.";
        }
      ];
    }

    (lib.mkIf (cfg.role == "agent") {
      services.k3s.serverAddr = "https://${controlPlaneIP}:6443";
    })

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
        extraFlags = [
          "--disable-cloud-controller"
          "--disable-network-policy"
          "--flannel-backend none"
          "--tls-san ${controlPlaneIP}"
        ];
      };
    })
  ];
}
