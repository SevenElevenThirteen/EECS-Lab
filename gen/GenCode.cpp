#include <cstdio>
#include <iostream>
#include <algorithm>
#include <string>
using namespace std;

int main()
{
    for (int in = 0; in <= 9; in++)
    {
        cout << "4'b";
        for (int t = 8; t >= 1; t >>= 1)
            cout << ((in & t) > 0);
        cout << ": out <= 7'b1111111\n";
    }
    return 0;
}