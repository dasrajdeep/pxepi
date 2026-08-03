#!/bin/bash

sudo setfacl -m u:www-data:--x /home/rajdeepd
sudo setfacl -m u:www-data:--x /home/rajdeepd/Source
sudo setfacl -m u:www-data:r-x /home/rajdeepd/Source/nwboot/imds
sudo setfacl -m u:www-data:r-x /home/rajdeepd/Source/nwboot/imds/cloud-init
sudo nginx -t && sudo systemctl reload nginx