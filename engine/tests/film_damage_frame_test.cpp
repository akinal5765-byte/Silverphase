#include "../src/pipeline/film_damage_frame.hpp"

#include <array>
#include <cassert>
#include <iostream>
#include <limits>
#include <string>

using namespace spk::film_damage;

static bool near(double a, double b) { return std::abs(a-b) < 1e-10; }
static void equal(DamageWindowMM a, DamageWindowMM b) {
    assert(near(a.x0,b.x0) && near(a.y0,b.y0) && near(a.x1,b.x1) && near(a.y1,b.y1));
}
static void expected(std::optional<ResolvedFilmMM> f, double w, double h) {
    assert(f && near(f->width,w) && near(f->height,h));
}
static bool rotate_check(ResolvedFilmMM f) {
    const DamageWindowMM interior{f.width*.12,f.height*.21,f.width*.91,f.height*.95};
    const DamageRaster zero{f,interior,{1200,800}};
    const DamageWindowPixels window{130,140,460,390};
    const auto ref=damage_tile_mm(zero,window);
    assert(ref);
    const std::array<DamageWindowPixels,4> rotated{{
        window,{410,130,660,460},{740,410,1070,660},{140,740,390,1070}
    }};
    for(uint8_t q=0;q<4;++q) for(bool mirror:{false,true}) {
        const DamagePixels dims=q%2 ? DamagePixels{800,1200} : DamagePixels{1200,800};
        auto box=rotated[q];
        if (mirror) {
            auto a=dims.width-box.x1; box.x1=dims.width-box.x0; box.x0=a;
        }
        auto got=damage_tile_mm({f,interior,dims,q,mirror},box);
        assert(got);
        equal(*got,*ref);
        auto large=damage_tile_mm({f,interior,{dims.width*4,dims.height*4},q,mirror},
                                  {box.x0*4,box.y0*4,box.x1*4,box.y1*4});
        assert(large);
        equal(*large,*ref);
    }
    return true;
}

int main(int argc, char**) {
    constexpr auto legacy=damage_plan({},DamageOutput::positive);
    static_assert(!legacy.active());
    constexpr auto dust=damage_plan({true,false,123,DamageFeed::unknown},DamageOutput::positive);
    constexpr auto both=damage_plan({true,true,123,DamageFeed::along_y},DamageOutput::positive);
    constexpr auto missing=damage_plan({true,true,123,DamageFeed::unknown},DamageOutput::positive);
    static_assert(dust.dust && !dust.scratches && dust.seed==both.seed && both.scratches);
    static_assert(missing.dust && !missing.scratches);
    static_assert(!damage_plan({true,true,9,DamageFeed::along_x},DamageOutput::negative).active());
    static_assert(!damage_plan({true,true,9,DamageFeed::along_x},DamageOutput::digital_intermediate).active());
    static_assert(display_feed(DamageFeed::along_x,1)==DamageFeed::along_y);
    static_assert(display_feed(DamageFeed::unknown,1)==DamageFeed::unknown);

    expected(resolve_damage_film({},36.,1.5),36.,24.);
    expected(resolve_damage_film({},36.,2./3.),24.,36.);
    expected(resolve_damage_film({},84.,1.5),84.,56.);
    expected(resolve_damage_film(ResolvedFilmMM{56.,69.5},84.,1.5),56.,69.5);
    expected(resolve_damage_film({},4.,6.),4.,4./6.); // no arbitrary 1mm short-edge floor
    expected(resolve_damage_film({},200.,3.),200.,200./3.);
    assert(!resolve_damage_film({},201.,3.));
    assert(!resolve_damage_film({},3.99,3.));
    assert(!resolve_damage_film({},25.,0.));
    assert(!resolve_damage_film({},std::numeric_limits<double>::quiet_NaN(),1.));
    assert(!resolve_damage_film(ResolvedFilmMM{69.5,0},84.,1.5));
    assert(!damage_tile_mm({{36.,24.},{0.,0.,36.,24.},{240,160}},{0,0,241,159}));
    assert(!damage_tile_mm({{36.,24.},{0.,0.,36.,24.},{240,160},4},{0,0,240,159}));
    assert(rotate_check({36,24}));
    assert(rotate_check({69.5,56}));
    assert(rotate_check({4,4./6.}));
    unsigned count=0;
    if(argc>1) {
        // Effective input fixtures from the actual Swift/JSON tables can be
        // supplied on stdin. For ordinary film, rows are long-mm + aspect.
        char source;
        double a,b,w,h;
        while (std::cin>>source>>a>>b>>w>>h) {
            assert(source=='f'||source=='g');
            const auto f=source=='f' ? resolve_damage_film({},a,b) :
                resolve_damage_film(ResolvedFilmMM{a,b},84.,1.5);
            expected(f,w,h);
            assert(rotate_check(*f));
            ++count;
        }
        assert(std::cin.eof() && count>0);
    }
    std::cout << "PASS native input, independent axes, off / negative / DI, "
              << "crop, turns, mirror and 1x / 4x; " << count << " external fixtures\n";
}
