.PHONY: build up check report preview test

build:
	./deploy.sh --build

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
	bash tests/base-image.bash
	bash tests/classroom.bash
	bash tests/acceptance.bash "$(CURDIR)"
