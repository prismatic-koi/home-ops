# home-ops

## Project Purpose

The purpose of this project is to define and manage the infrastructure of my home environment. This includes various applications and services running on a Kubernetes cluster, which is managed by Flux. The project aims to provide a reliable and scalable home infrastructure setup.

## History
This repository was boostrapped using an older version of the [onedr0p/cluster-template](https://github.com/onedr0p/cluster-template), back when it was using general purpose operating systems and k3s.
Over the years I've made a lot of changes and upgrades, including switching to use NixOS over Ubuntu in late 2026.

## Features

- **Kubernetes Cluster**: The core of the infrastructure is a Kubernetes cluster, which provides a scalable and resilient environment for running applications
- **NixOS Flake**: The declarative operating system that allows reliable management of the host nodes, It makes coordinating changes that affect host and cluster much easier.
- **Flux**: Flux is used for continuous deployment, ensuring that the cluster state is always in sync with the configuration defined in this repository.

## Components

- **Kubernetes**: The core platform for running containerized applications.
- **NixOS**: Declarative management of the host nodes.
- **Flux**: Manages the continuous deployment of applications to the Kubernetes cluster.
- **Longhorn**: Provides persistent storage for the Kubernetes cluster.
- **SOPS**: Manages the encryption and decryption of secrets.

