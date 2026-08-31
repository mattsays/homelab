#!/bin/bash

if [ -z "$1" ]; then
    echo "Usage: $0 <service_name>"
    exit 1
fi

SERVICE="$1"
BASE_FOLDER='/Users/mattia/Documents/homelab/ansible'
INVENTORY_FILE="$BASE_FOLDER/inventory.yaml"
TERRAFORM_FILE="$BASE_FOLDER/../terraform/main.tf"
SSH_KEY="~/.ssh/puccia.key"

# Find IP
ip=""

if [ "$SERVICE" = "pve" ]; then
    ip="10.0.46.1"
else
    # 1. Try to find in inventory.yaml
    inventory_ip=$(grep -A 1 "^    $SERVICE:" "$INVENTORY_FILE" | grep 'ansible_host:' | awk '{print $2}')
    if [ ! -z "$inventory_ip" ]; then
        ip=$inventory_ip
    else
        # 2. Try to find in terraform main.tf
        vmid=$(awk "/name = \"$SERVICE\"/{flag=1; next} flag && /vmid =/{print \$3; flag=0; exit}" "$TERRAFORM_FILE")
        if [ ! -z "$vmid" ]; then
            ip="10.0.46.$vmid"
        fi
    fi
fi

if [ -z "$ip" ]; then
    echo "Could not find IP for service $SERVICE."
    exit 1
fi

echo "Connecting to $SERVICE at $ip..."
ssh -i ~/.ssh/puccia.key "root@$ip"
