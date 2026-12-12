# make        build MiQat and open it
# make build  build only
# make test   run the package tests
# make dmg    build a disk image to share
# make clean  remove the build folder and the generated project
.PHONY: run build test dmg clean

run:
	@scripts/run.sh run

build:
	@scripts/run.sh build

test:
	@scripts/run.sh test

dmg:
	@scripts/run.sh dmg

clean:
	@scripts/run.sh clean
