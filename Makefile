.PHONY: build up check report preview test

build:
	./init.sh
	docker compose build web

up:
	./deploy.sh

check:
	./check.sh

report:
	./init.sh
	./analyze.sh --log data/samples/access.log --top 10 --out out

preview:
	./daily.sh --preview

test:
	bash tests/acceptance.bash "$(CURDIR)"
