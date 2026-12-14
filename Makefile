# make        build MiQat and open it
# make build  build only
# make two    open MiQat twice, as two separate people
# make test   run the package tests
# make dmg    build a disk image to share
# make screenshots  capture the README screenshots from the app's demo mode
# make clean  remove the build folder and the generated project
.PHONY: run build two test dmg screenshots clean

run:
	@scripts/run.sh run

build:
	@scripts/run.sh build

two:
	@scripts/run.sh two

test:
	@scripts/run.sh test

dmg:
	@scripts/run.sh dmg

screenshots:
	@scripts/screenshots.sh

clean:
	@scripts/run.sh clean
