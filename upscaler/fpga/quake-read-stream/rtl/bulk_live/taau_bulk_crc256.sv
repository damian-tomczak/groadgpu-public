// Reflected IEEE CRC32 over32 little-endian bytes each cycle.
// Generated exact GF(2) matrix; parity reductions allow balanced XOR trees.
// Initial/final complements are owned by the packet frontend.
module taau_bulk_crc256(input wire [31:0] crc_in,input wire [255:0] data_in,output wire [31:0] crc_out);
    wire [287:0] bits_in={data_in,crc_in};
    assign crc_out[0]=^(bits_in & 288'h04d101df481b4e5af182fa07eb46de2f17830a34c6f00657cee3d5017448211274482112);
    assign crc_out[1]=^(bits_in & 288'h09a203be90369cb5e305f40fd68dbc5e2f0614698de00caf9dc7aa02e8904225e8904225);
    assign crc_out[2]=^(bits_in & 288'h1344077d206d396bc60be81fad1b78bc5e0c28d31bc0195f3b8f5405d120844ad120844a);
    assign crc_out[3]=^(bits_in & 288'h26880efa40da72d78c17d03f5a36f178bc1851a6378032be771ea80ba2410895a2410895);
    assign crc_out[4]=^(bits_in & 288'h4d101df481b4e5af182fa07eb46de2f17830a34c6f00657cee3d50174482112a4482112a);
    assign crc_out[5]=^(bits_in & 288'h9a203be90369cb5e305f40fd68dbc5e2f0614698de00caf9dc7aa02e8904225589042255);
    assign crc_out[6]=^(bits_in & 288'h3091760d4ec8d8e6913c7bfd3af155eaf74187057af193a47616955c664065b8664065b8);
    assign crc_out[7]=^(bits_in & 288'h6122ec1a9d91b1cd2278f7fa75e2abd5ee830e0af5e32748ec2d2ab8cc80cb71cc80cb71);
    assign crc_out[8]=^(bits_in & 288'hc245d8353b23639a44f1eff4ebc557abdd061c15ebc64e91d85a5571990196e3990196e3);
    assign crc_out[9]=^(bits_in & 288'h805ab1b53e5d896e786125ee3ccc7178ad8f321f117c9b747e577fe2464b0cd4464b0cd4);
    assign crc_out[10]=^(bits_in & 288'h046462b534a05c860140b1db92de3cde4c9d6e0ae40930bf324d2ac5f8de38bbf8de38bb);
    assign crc_out[11]=^(bits_in & 288'h08c8c56a6940b90c028163b725bc79bc993adc15c812617e649a558bf1bc7176f1bc7176);
    assign crc_out[12]=^(bits_in & 288'h11918ad4d28172180502c76e4b78f3793275b82b9024c2fcc934ab17e378e2ece378e2ec);
    assign crc_out[13]=^(bits_in & 288'h232315a9a502e4300a058edc96f1e6f264eb7057204985f99269562fc6f1c5d8c6f1c5d8);
    assign crc_out[14]=^(bits_in & 288'h46462b534a05c860140b1db92de3cde4c9d6e0ae40930bf324d2ac5f8de38bb08de38bb0);
    assign crc_out[15]=^(bits_in & 288'h8c8c56a6940b90c028163b725bc79bc993adc15c812617e649a558bf1bc717601bc71760);
    assign crc_out[16]=^(bits_in & 288'h1dc9ac92600c6fdaa1ae8ce35cc9e9bc30d8888dc4bc299b5da9647f43c60fd243c60fd2);
    assign crc_out[17]=^(bits_in & 288'h3b935924c018dfb5435d19c6b993d37861b1111b89785336bb52c8fe878c1fa5878c1fa5);
    assign crc_out[18]=^(bits_in & 288'h7726b2498031bf6a86ba338d7327a6f0c362223712f0a66d76a591fd0f183f4a0f183f4a);
    assign crc_out[19]=^(bits_in & 288'hee4d649300637ed50d74671ae64f4de186c4446e25e14cdaed4b23fa1e307e951e307e95);
    assign crc_out[20]=^(bits_in & 288'hd84bc8f948ddb3f0eb6a343227d845ec1a0b82e88d329fe2147592f54828dc394828dc39);
    assign crc_out[21]=^(bits_in & 288'hb446902dd9a029bb27569263a4f655f723940fe5dc953993e608f0ebe4199960e4199960);
    assign crc_out[22]=^(bits_in & 288'h6c5c2184fb5b1d2cbf2fdec0a2aa75c150ab15ff7fda757002f234d6bc7b13d3bc7b13d3);
    assign crc_out[23]=^(bits_in & 288'hd8b84309f6b63a597e5fbd814554eb82a1562bfeffb4eae005e469ad78f627a778f627a7);
    assign crc_out[24]=^(bits_in & 288'hb5a187cca5773ae80d3d810561ef092a552f5dc93999d397c52b065b85a46e5d85a46e5d);
    assign crc_out[25]=^(bits_in & 288'h6f920e4602f53b8aebf9f80d2898cc7bbdddb1a6b5c3a17844b5d9b67f00fda87f00fda8);
    assign crc_out[26]=^(bits_in & 288'hdf241c8c05ea7715d7f3f01a513198f77bbb634d6b8742f0896bb36cfe01fb50fe01fb50);
    assign crc_out[27]=^(bits_in & 288'hba9938c743cfa0715e651a334925efc1e0f5ccae11fe83b6dc34b3d8884bd7b2884bd7b2);
    assign crc_out[28]=^(bits_in & 288'h71e37051cf840eb84d48ce61790d01acd6689368e50d013a768ab2b064df8e7764df8e77);
    assign crc_out[29]=^(bits_in & 288'he3c6e0a39f081d709a919cc2f21a0359acd126d1ca1a0274ed156560c9bf1cefc9bf1cef);
    assign crc_out[30]=^(bits_in & 288'hc35cc098760b74bbc4a1c3820f72d89c4e21479752c402be14c91fc0e73618cde73618cd);
    assign crc_out[31]=^(bits_in & 288'h826880efa40da72d78c17d03f5a36f178bc1851a6378032be771ea80ba241089ba241089);
endmodule
