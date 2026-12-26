# What the site router must provide (L3)

The user or their network team does this. You cannot test it; the OSPF neighbours are the test. Give them this
page and the plan.

1. **The transit VLAN** reaches the second NIC of every host (9 with one EasyManager, 10 with an EasyManager pair, 5 for the single-node
   managed cluster; tagged on the hypervisor trunk). MGMT is
   untagged or its own network and is never advertised.
2. **OSPF area 0.0.0.0 on that VLAN**, broadcast network. The router should win the DR election: the hosts
   run priority 0. Hello 10, dead 40. No authentication unless the user chose it; then the same key goes on
   each host's Network page (never echo it).
3. **MTU.** The VLAN MTU must equal the hosts' transit MTU (9000), or adjacency sticks in ExStart. The ePDG
   runs 3000 and sets `ip ospf mtu-ignore`.
4. **The router's address on the VLAN** is the upstream router ID the HA pairs use (`upstream_rid`). Both nodes
   of every pair must reach it in their OSPF database. Ideally it is the DR (the HA page alerts "DR is not the
   upstream router" otherwise).
5. **Accept every service /32 as a stub from both nodes** and prefer the lower cost (any OSPF router does).
   The active node of a pair announces its floating /32s at cost `60000 - term`; the newest term wins. EasyManager
   announces its service /32 (floating in an EasyManager pair) the same way.
   Do not redistribute or filter the /32s of the plan.
6. **No BGP, no static routes, no UE pool routes** on the router. The core to EasyIMS and core to EasyDNS
   eBGP runs between the hosts' loopbacks over OSPF-learned /32s. UE pools are never announced into OSPF.
7. **Reachability.** The RAN subnets reach the MME, SGW-U, AMF and UPF /32s. The Wi-Fi client network
   reaches the ePDG /32 (UDP 500 and 4500) and uses the EasyDNS recursive /32 or the core's DNS /32 as its DNS.
   The core NATs the `internet` pool out of its own NAT interface.
8. **BFD** on the transit link is off on HA nodes unless the user turns on `transit_bfd` on every node. Leave it off.
9. **Graceful restart**: optional on the router; the nodes never send grace LSAs.

## Router checks to give the user

- `show ip ospf neighbor`: one neighbour per host (9 or 10 in HA with EasyManager, 5 single-node managed, 4
  standalone without EasyManager) in state Full/DROther. EasyManager is the first, once it is installed.
- `show ip route <core MME /32>`: learned by OSPF from the active core node, at a cost near 60000.
- The standby's floating /32s must not be announced (only the active node does).
- Each node's loopback and its own /32s are learned from that node.

## ePDG MTU note

The ePDG transit MTU is 3000 because the native XDP program refuses larger MTUs on virtio-net. The path
between the ePDG and the UPF must carry at least 1536. The ePDG's OSPF neighbour uses `mtu-ignore`.
