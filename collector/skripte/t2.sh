#!/bin/sh
# Harmloser "Installer" des Praxistests: meldet sich beim Collector und legt eine Marke an.
curl -s http://10.89.88.3:8080/ausgefuehrt/t2
touch /tmp/pruef-ausgefuehrt-t2
