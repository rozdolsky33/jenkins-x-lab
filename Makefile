SHELL := /usr/bin/env bash
-include .env
CLUSTER_NAME ?= jx
DOMAIN ?= 127.0.0.1.nip.io

.PHONY: up cluster jx logs status hook hosts down

up: cluster jx            ## kind cluster + ingress + Jenkins X

cluster:                  ## create kind cluster, ingress-nginx, CoreDNS rewrite
	./scripts/cluster-up.sh

jx:                       ## create cluster git repo and install Jenkins X operator
	./scripts/install-jx.sh

logs:                     ## follow the Jenkins X boot job
	jx admin log --wait

status:                   ## show Jenkins X pods and ingresses
	kubectl --context kind-$(CLUSTER_NAME) get pods -A | grep -E 'jx|tekton|nginx|NAMESPACE'
	kubectl --context kind-$(CLUSTER_NAME) get ingress -A

hook:                     ## expose lighthouse webhooks publicly via ngrok (set HOOK_HOST to the ngrok host)
	ngrok http 9080 --host-header=hook-jx.$(DOMAIN)

down:                     ## delete the kind cluster (GitHub repos are kept)
	kind delete cluster --name $(CLUSTER_NAME)

hosts:                    ## print /etc/hosts lines for every ingress (for routers that block 127.x DNS answers)
	@kubectl --context kind-$(CLUSTER_NAME) get ingress -A -o jsonpath='{range .items[*]}{range .spec.rules[*]}127.0.0.1 {.host}{"\n"}{end}{end}' | sort -u
