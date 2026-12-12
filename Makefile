# make        build MiQat and open it
# make build  build only
# make test   run the package tests
# make clean  remove the build folder and the generated project
.PHONY: run build test clean

run:
	@scripts/run.sh run

build:
	@scripts/run.sh build

test:
	@scripts/run.sh test

clean:
	@scripts/run.sh clean
