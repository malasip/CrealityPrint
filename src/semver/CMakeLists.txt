cmake_minimum_required(VERSION 4.1)
project(semver)

add_library(semver STATIC
    semver.c
    semver.h
)

encoding_check(semver)
