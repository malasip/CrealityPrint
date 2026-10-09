# PrusaSlicer specific CMake

cmake_minimum_required(VERSION 4.1)
project(qoi)

add_library(qoi STATIC
    qoi.h
    qoilib.c
)
