# The repository in a container, so it can be built, tested and demonstrated without running anything on your own
# machine. Foundry's official image, pinned by digest (forge, cast and anvil 1.8.3, Ubuntu 22.04, non-root user).
FROM ghcr.io/foundry-rs/foundry@sha256:2e4287278639262de76db72477301d5d3212fa1b1cce710d7d148750a46ce9e7

WORKDIR /home/foundry/repo
COPY --chown=foundry:foundry . .

# The only network use of the build: the pinned libraries, each checked against its commit by install-deps.sh.
# After this, tests run with the network switched off (./run.sh container test).
RUN ./install-deps.sh && forge build

ENTRYPOINT []
CMD ["./run.sh", "test"]
