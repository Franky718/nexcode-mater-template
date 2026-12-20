/interface bridge add name=br-nexcode vlan-filtering=yes
/interface vlan add interface=br-nexcode name=vlan10-mgmt vlan-id=10
/interface vlan add interface=br-nexcode name=vlan20-lan  vlan-id=20
/interface vlan add interface=br-nexcode name=vlan30-iot  vlan-id=30
/interface vlan add interface=br-nexcode name=vlan40-dmz  vlan-id=40
/interface wireguard add name=wg-nexcode listen-port=51820
/ip firewall filter add chain=input action=drop connection-state=invalid comment="NEXCODE-OS-v7"
