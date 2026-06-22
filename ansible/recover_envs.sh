#!/bin/bash

# Configuration
INVENTORY_FILE="inventory.yaml"
TERRAFORM_FILE="../terraform/main.tf"
SSH_KEY="~/.ssh/puccia.key"

# Find all dummy files
find . -type f -name '*dummy*' | while read -r filepath; do
    # Get the directory (service name)
    dir_path=$(dirname "$filepath")
    service=$(basename "$dir_path")
    
    # Get the filename without .dummy or dummy.
    filename=$(basename "$filepath" | sed 's/\.dummy//g' | sed 's/dummy\.//g')
    
    echo "Processing service: $service, file: $filename"
    
    # Find IP
    ip=""
    
    # 1. Try to find in inventory.yaml
    inventory_ip=$(grep -A 1 "^    $service:" "$INVENTORY_FILE" | grep 'ansible_host:' | awk '{print $2}')
    if [ ! -z "$inventory_ip" ]; then
        ip=$inventory_ip
    else
        # 2. Try to find in terraform main.tf
        vmid=$(awk "/name = \"$service\"/{flag=1; next} flag && /vmid =/{print \$3; flag=0; exit}" "$TERRAFORM_FILE")
        if [ ! -z "$vmid" ]; then
            ip="10.0.46.$vmid"
        fi
    fi
    
    if [ -z "$ip" ]; then
        echo "Could not find IP for service $service. Skipping."
        continue
    fi
    
    echo "Found IP for $service: $ip"
    
    # Determine remote path. We assume it's in /opt/$service
    remote_path="/opt/$service/$filename"
    
    # Try to copy file
    echo "Copying root@$ip:$remote_path to $dir_path/$filename"
    scp -i ~/.ssh/puccia.key -o StrictHostKeyChecking=no -q "root@$ip:$remote_path" "$dir_path/$filename"
    
    if [ $? -eq 0 ]; then
        echo "Successfully recovered $filename for $service"
    else
        echo "Failed to recover $filename for $service"
    fi
    echo "----------------------------------------"
done