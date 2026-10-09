cmake_minimum_required(VERSION 4.1)
project(HintsToPot)

add_executable(hintsToPot
    HintsToPot.cpp)

target_link_libraries(hintsToPot PRIVATE boost_libs)

#encoding_check(HintsToPot)



